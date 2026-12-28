import 'dart:async';
import 'dart:math';

import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/concurrency/request_sequencer.dart';
import 'package:trooper/src/config/query_conflict_policy.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/state/visible_data.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

/// What the [QueryEngine] needs to know about one read: the query, its
/// parameter and the state it updates.
///
/// `QueryTrooper` has one state, `KeyedQueryTrooper` one per entity key. Both
/// share the engine and differ only in their request.
abstract interface class QueryRequest<T> {
  /// Identifies the query, its entity key and its parameter.
  QueryKey get key;

  /// Whether [key] has the parameter that was requested last. Only that one
  /// may change the visible state.
  bool get isActive;

  /// The visible state.
  StatefulData<T> get state;
  set state(StatefulData<T> value);

  /// Loads the value from its source.
  Future<T> fetch(TrooperCancelToken token);

  /// Applies `transformRequestResult`.
  FutureOr<T> transform(T data);

  /// Runs the `onRequestStarted` side effect.
  void onStarted();

  /// Runs the `onData` side effect.
  void onData(T data);

  /// Runs the `onError` side effect.
  void onError(Object error, StackTrace stackTrace);

  /// Called when a fetch has ended, whatever its outcome.
  void onFetchEnded();
}

/// Reads through L1, L2 and the source, for single and keyed queries.
final class QueryEngine<T> {
  /// Creates the engine of one trooper.
  QueryEngine({
    required this._config,
    required this._cache,
    required this._queue,
    required this._telemetry,
    required this._stored,
  });

  final TrooperConfig _config;
  final CacheStore _cache;
  final TrooperQueryQueue _queue;
  final TelemetryHub _telemetry;
  final StoredValues<T> _stored;

  final RequestSequencer _sequencer = RequestSequencer();

  /// Everything that is still running, including superseded fetches, by entity
  /// key. Many keys may load at once, so no lookup may walk through all of them.
  final Map<Object?, List<_Operation<T>>> _running = {};

  /// The operations that further reads of the same key can join.
  final Map<QueryKey, _Operation<T>> _reads = {};
  final Map<QueryKey, _Operation<T>> _fetches = {};

  /// Counts the calls of [abandon], to drop values that were read before.
  int _abandoned = 0;

  /// Counts the calls of [get], to tell older reads from newer ones.
  int _calls = 0;

  /// Whether old data stays visible while it loads again and next to an error.
  bool get keepsStaleData => _keepsStaleData;

  bool get _keepsStaleData =>
      _config.stalePolicy == StalePolicy.keepStaleWhileRevalidate;

  /// Returns the value for [request], from the cheapest tier that has it.
  ///
  /// Without [readsStorage], persisted values are skipped: after an
  /// invalidation they are out of date, even if the storage failed to delete
  /// them.
  Future<T> get(
    QueryRequest<T> request, {
    required bool forceRefresh,
    required bool parameterChanged,
    bool readsStorage = true,
  }) async {
    final key = request.key;
    final call = ++_calls;
    if (forceRefresh || !_config.hasCache) {
      return _load(
        request,
        call: call,
        forceRefresh: forceRefresh,
        parameterChanged: parameterChanged,
      );
    }

    final entry = _cache.getEntry<T>(key);
    if (entry != null) {
      _reportHit(key, entry.metadata, isFresh: entry.isFresh);
      if (entry.isFresh) {
        _show(request, DataLoaded(entry.data, metadata: entry.metadata));
        return entry.data;
      }
      if (_keepsStaleData) {
        return _revalidate(request, entry.data, entry.metadata, call: call);
      }
    } else if (readsStorage && _stored.isEnabledFor(key)) {
      // Data of another parameter must not stay visible during the read.
      if (parameterChanged) _show(request, DataLoading<T>());
      return _readStored(request, call: call);
    }
    return _load(
      request,
      call: call,
      forceRefresh: false,
      parameterChanged: parameterChanged,
    );
  }

  /// Reads the known value of [key] without fetching it or changing the state,
  /// or returns `null` at once if values of [key] are not persisted.
  ///
  /// Completes with `null` if there is nothing that may be shown.
  Future<CacheEntry<T>?>? readKnown(QueryKey key) =>
      _config.hasCache && _stored.isEnabledFor(key) ? _readKnown(key) : null;

  Future<CacheEntry<T>?> _readKnown(QueryKey key) async {
    final abandoned = _abandoned;
    final cached = _cache.getEntry<T>(key);
    final entry =
        cached ??
        await _stored.restore(
          key,
          isCurrent: () =>
              abandoned == _abandoned && _cache.getEntry<T>(key) == null,
          allowExpired: _keepsStaleData,
        );
    if (abandoned != _abandoned) return null;
    // A newer value may have arrived during the read.
    final known = cached ?? _cache.getEntry<T>(key) ?? entry;
    if (known == null || !known.isFresh && !_keepsStaleData) return null;
    _reportHit(key, known.metadata, isFresh: known.isFresh);
    return known;
  }

  /// Writes a value that was set from outside.
  ///
  /// It wins over every read of the same key that started before.
  void set(QueryRequest<T> request, T data) {
    final key = request.key;
    _outdateReads(key);
    _fetches[key]?.isOutdated = true;
    _sequencer.settle(key, _sequencer.begin(key));
    request.state = DataLoaded(
      data,
      metadata: _putCache(key, data, DataSource.local),
    );
    if (_telemetry.hasListeners) {
      _telemetry.emit(DataSetEvent(key, source: DataSource.local));
    }
    _stored.save(key, data);
    request.onData(data);
  }

  /// What is running for the entity key of [key], with any parameter.
  List<_Operation<T>> _runningLike(QueryKey key) =>
      _running[key.key] ?? const [];

  void _start(_Operation<T> operation) =>
      _running.putIfAbsent(operation.key.key, () => []).add(operation);

  void _finish(_Operation<T> operation) {
    final slot = _running[operation.key.key]?..remove(operation);
    if (slot != null && slot.isEmpty) _running.remove(operation.key.key);
  }

  /// Running storage reads of [key] must not undo a newer value.
  void _outdateReads(QueryKey key) {
    for (final operation in _runningLike(key)) {
      if (operation.key == key) operation.isOverwritten = true;
    }
  }

  /// Shows that the visible data is about to be loaded again.
  void showReloading(QueryRequest<T> request) {
    if (!request.state.hasVisibleData) return;
    _show(
      request,
      DataRefreshing(
        request.state.visibleData as T,
        metadata: request.state.metadataOrNull,
      ),
    );
  }

  /// Loads the visible data again in the background.
  ///
  /// It stays visible meanwhile, because it has not expired yet.
  void refetchVisible(QueryRequest<T> request) {
    final state = request.state;
    final metadata = state.metadataOrNull;
    if (state is! DataLoaded<T> || metadata == null) return;
    _revalidate(request, state.data, metadata, call: ++_calls);
  }

  /// Hides the visible data if stale data is discarded, whether it is loading
  /// again or that has failed.
  void hideStale(QueryRequest<T> request) {
    if (_keepsStaleData) return;
    switch (request.state) {
      case DataRefreshing<T>():
        _show(request, DataLoading<T>());
      case DataError<T>(:final error, :final stackTrace):
        _show(request, DataError<T>(error, stackTrace: stackTrace));
      default:
    }
  }

  /// Detaches running reads, so that they change neither state nor caches.
  void abandon([bool Function(QueryKey key)? where]) {
    _abandoned++;
    bool matches(QueryKey key) => where == null || where(key);
    for (final operation in _running.values.expand((slot) => slot)) {
      if (matches(operation.key)) operation.isAbandoned = true;
    }
    _reads.removeWhere((key, _) => matches(key));
    _fetches.removeWhere((key, _) => matches(key));
  }

  /// Like [abandon] for everything, and cancels the running fetches.
  void dispose() {
    final running = [..._running.values.expand((slot) => slot)];
    abandon();
    for (final operation in running) {
      final token = operation.token;
      if (token == null) continue;
      _queue.cancelUnshared(
        operation.key,
        token,
        reason: '"${operation.key.name}" was disposed',
      );
    }
  }

  Future<T> _readStored(QueryRequest<T> request, {required int call}) {
    final key = request.key;
    final joined = _config.deduplicate ? _reads[key] : null;
    if (joined != null) {
      joined.call = max(call, joined.call);
      return joined.future;
    }

    final operation = _Operation<T>(key, call);
    _start(operation);
    _reads[key] = operation;
    return operation.future = _restoreOrLoad(request, operation);
  }

  Future<T> _restoreOrLoad(
    QueryRequest<T> request,
    _Operation<T> operation,
  ) async {
    final key = request.key;
    final CacheEntry<T>? entry;
    try {
      entry = await _stored.restore(
        key,
        isCurrent: () => !operation.isAbandoned && !operation.isOverwritten,
        allowExpired: _keepsStaleData,
      );
    } finally {
      // From here on this call waits for a fetch like any other. That fetch may
      // be cancelled and replaced, so nobody may join it through this read.
      _finish(operation);
      if (identical(_reads[key], operation)) _reads.remove(key);
    }
    if (operation.isAbandoned) {
      throw TrooperCancelledException(
        message:
            'The read of ${key.describe()} was invalidated or disposed '
            'before it finished.',
      );
    }
    if (_isSuperseded(operation)) {
      throw TrooperCancelledException(
        message:
            'The read of ${key.describe()} was superseded by a newer request.',
      );
    }
    if (operation.isOverwritten) {
      final written = _cache.getEntry<T>(key);
      if (written != null) {
        // A cancelled fetch may have left the loading state to this read.
        if (request.state.isLoading && !_fetches.containsKey(key)) {
          _show(request, DataLoaded(written.data, metadata: written.metadata));
        }
        return written.data;
      }
    }
    if (entry != null) {
      _cache.putEntry(key, entry);
      _reportHit(key, entry.metadata, isFresh: entry.isFresh);
      if (!entry.isFresh) {
        return _revalidate(
          request,
          entry.data,
          entry.metadata,
          call: operation.call,
        );
      }
      _show(request, DataLoaded(entry.data, metadata: entry.metadata));
      return entry.data;
    }
    return _load(
      request,
      call: operation.call,
      forceRefresh: false,
      parameterChanged: false,
    );
  }

  /// Whether a newer fetch for another parameter must not be cancelled by what
  /// [read] would fetch.
  bool _isSuperseded(_Operation<T> read) =>
      _config.conflictPolicy == QueryConflictPolicy.cancel &&
      _runningLike(read.key).any(
        (other) =>
            identical(_fetches[other.key], other) &&
            other.call > read.call &&
            other.key != read.key,
      );

  /// Serves [data] at once and refreshes it in the background.
  T _revalidate(
    QueryRequest<T> request,
    T data,
    DataMetadata metadata, {
    required int call,
  }) {
    if (_telemetry.hasListeners) {
      _telemetry.emit(SWRTriggeredEvent(request.key));
    }
    _show(request, DataRefreshing(data, metadata: metadata));
    _fetch(request, call: call, forceRefresh: false, staleData: data).ignore();
    return data;
  }

  /// Fetches from the source and shows that it is loading.
  Future<T> _load(
    QueryRequest<T> request, {
    required int call,
    required bool forceRefresh,
    required bool parameterChanged,
  }) {
    final key = request.key;
    final entry = _cache.getEntry<T>(key);
    // Data of another parameter must not appear under this one.
    final shown = parameterChanged || !request.isActive ? null : request.state;
    final hasStaleData = entry != null || (shown?.hasVisibleData ?? false);
    final staleData = entry != null ? entry.data : shown?.visibleData;

    final joinsRefresh =
        !forceRefresh && _joinableFetch(key) != null && request.state.isLoading;
    if (!joinsRefresh || parameterChanged) {
      _show(
        request,
        hasStaleData && _keepsStaleData
            ? DataRefreshing(
                staleData as T,
                metadata: entry?.metadata ?? shown?.metadataOrNull,
              )
            : DataLoading<T>(),
      );
    }
    return _fetch(
      request,
      call: call,
      forceRefresh: forceRefresh,
      staleData: staleData,
    );
  }

  /// The running fetch of [key] whose response a new caller may share.
  _Operation<T>? _joinableFetch(QueryKey key) {
    final fetch = _fetches[key];
    return _config.deduplicate && fetch != null && !fetch.isOutdated
        ? fetch
        : null;
  }

  /// Starts a fetch, or joins the one that is running for the same key.
  Future<T> _fetch(
    QueryRequest<T> request, {
    required int call,
    required bool forceRefresh,
    required T? staleData,
  }) {
    final key = request.key;
    final joined = forceRefresh ? null : _joinableFetch(key);
    if (joined != null) {
      joined.call = max(call, joined.call);
      return joined.future;
    }

    // An older call may replace the fetch of a newer one, then it stands for it.
    final operation = _Operation<T>(key, max(call, _fetches[key]?.call ?? 0));
    switch (_config.conflictPolicy) {
      case QueryConflictPolicy.forward:
        _fetches[key]?.replacement = operation;
      case QueryConflictPolicy.cancel:
        // The queue is about to cancel them, so nobody may join them.
        for (final other in _runningLike(key)) {
          if (identical(_fetches[other.key], other)) _fetches.remove(other.key);
        }
      case QueryConflictPolicy.parallel:
    }
    // Another trooper may share its request through the queue. A request of
    // this one that was not joined above is too old to be joined there.
    final sharesRequests =
        _config.deduplicate &&
        !_runningLike(key).any(
          (other) =>
              other.token != null && !other.isAbandoned && other.key == key,
        );
    _start(operation);
    _fetches[key] = operation;
    return operation.future = _runFetch(
      request,
      operation,
      forceRefresh: forceRefresh,
      deduplicate: sharesRequests,
      staleData: staleData,
    );
  }

  Future<T> _runFetch(
    QueryRequest<T> request,
    _Operation<T> operation, {
    required bool forceRefresh,
    required bool deduplicate,
    required T? staleData,
  }) async {
    final key = request.key;
    final stopwatch = Stopwatch()..start();
    if (_telemetry.hasListeners) _telemetry.emit(RequestStartedEvent(key));
    request.onStarted();

    final sequence = _sequencer.begin(key);
    bool? isLatest;
    // Settles exactly once; false if a newer request was applied already.
    bool claim() => isLatest ??= _sequencer.settle(key, sequence);

    try {
      var result = await _queue.execute<T>(
        key: key,
        forceRefresh: forceRefresh,
        deduplicate: deduplicate,
        conflictPolicy: _config.conflictPolicy,
        timeout: _config.timeout,
        retryPolicy: _config.retryPolicy,
        action: (token) {
          operation.token = token;
          return request.fetch(token);
        },
      );
      stopwatch.stop();

      final replacement = operation.replacement;
      if (replacement != null) {
        // The newer request updates state and caches and runs the side effects.
        result = await replacement.future;
      } else {
        result = await request.transform(result);
        if (!operation.isAbandoned && claim()) {
          _outdateReads(key);
          final metadata = _putCache(key, result, DataSource.network);
          _stored.save(key, result, stopwatch: stopwatch);
          _show(request, DataLoaded(result, metadata: metadata));
          request.onData(result);
        }
      }

      if (_telemetry.hasListeners) {
        _telemetry.emit(
          RequestCompletedEvent(
            key,
            duration: stopwatch.elapsed,
            source: DataSource.network,
          ),
        );
      }
      return result;
    } catch (error, stackTrace) {
      stopwatch.stop();
      if (_telemetry.hasListeners) {
        _telemetry.emit(
          RequestErrorEvent(
            key,
            error: error,
            duration: stopwatch.elapsed,
            stackTrace: stackTrace,
          ),
        );
      }
      if (operation.replacement == null) {
        if (!operation.isAbandoned) {
          if (error is TrooperCancelledException) {
            _restoreAfterCancel(request, operation);
          } else if (claim()) {
            _show(
              request,
              DataError<T>(
                error,
                stackTrace: stackTrace,
                // Newer data may have arrived since this request started.
                staleData:
                    request.state.visibleData ??
                    (_keepsStaleData ? staleData : null),
              ),
            );
          }
        }
        request.onError(error, stackTrace);
      }
      rethrow;
    } finally {
      claim();
      _finish(operation);
      if (identical(_fetches[key], operation)) _fetches.remove(key);
      request.onFetchEnded();
    }
  }

  /// Ends the loading state of a cancelled request that nothing replaced.
  void _restoreAfterCancel(QueryRequest<T> request, _Operation<T> cancelled) {
    final isReplaced = _runningLike(cancelled.key).any(
      (other) =>
          !identical(other, cancelled) &&
          !other.isAbandoned &&
          other.key == cancelled.key,
    );
    if (isReplaced) return;
    switch (request.state) {
      case DataRefreshing<T>(:final data, :final metadata):
        _show(request, DataLoaded(data, metadata: metadata));
      case DataLoading<T>():
        _show(request, DataInitial<T>());
      default:
    }
  }

  void _show(QueryRequest<T> request, StatefulData<T> state) {
    if (request.isActive) request.state = state;
  }

  DataMetadata? _putCache(QueryKey key, T data, DataSource source) {
    if (!_config.hasCache) return null;
    _cache.put<T>(key, data, timeToLive: _config.timeToLive, source: source);
    return _cache.getEntry<T>(key)?.metadata;
  }

  void _reportHit(
    QueryKey key,
    DataMetadata metadata, {
    required bool isFresh,
  }) {
    if (!_telemetry.hasListeners) return;
    _telemetry.emit(CacheHitEvent(key, isFresh: isFresh, metadata: metadata));
  }
}

/// A storage read or a fetch that has not finished yet.
final class _Operation<T> {
  _Operation(this.key, this.call);

  final QueryKey key;

  /// The newest call of `get()` that waits for this operation.
  int call;

  /// The token of a running fetch, unless another trooper runs it.
  TrooperCancelToken? token;

  /// Completes with what every caller of this operation receives.
  late final Future<T> future;

  /// The query was invalidated or disposed; the outcome must not be applied.
  bool isAbandoned = false;

  /// A newer value was set or fetched while the storage read was running.
  bool isOverwritten = false;

  /// A newer value was set, so later callers need a new fetch.
  bool isOutdated = false;

  /// The newer request that took over the callers of this one.
  _Operation<T>? replacement;
}
