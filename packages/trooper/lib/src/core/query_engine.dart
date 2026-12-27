import 'dart:async';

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

  /// Everything that is still running, including superseded fetches.
  final Set<_Operation<T>> _running = {};

  /// The operations that further reads of the same key can join.
  final Map<QueryKey, _Operation<T>> _reads = {};
  final Map<QueryKey, _Operation<T>> _fetches = {};

  bool get _keepsStaleData =>
      _config.stalePolicy == StalePolicy.keepStaleWhileRevalidate;

  /// Returns the value for [request], from the cheapest tier that has it.
  Future<T> get(
    QueryRequest<T> request, {
    required bool forceRefresh,
    required bool parameterChanged,
  }) async {
    final key = request.key;
    if (forceRefresh || !_config.hasCache) {
      return _load(
        request,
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
        return _revalidate(request, entry.data, entry.metadata);
      }
    } else if (_stored.isEnabledFor(key)) {
      // Data of another parameter must not stay visible during the read.
      if (parameterChanged) _show(request, DataLoading<T>());
      return _readStored(request, parameterChanged: parameterChanged);
    }
    return _load(
      request,
      forceRefresh: false,
      parameterChanged: parameterChanged,
    );
  }

  /// Writes a value that was set from outside.
  ///
  /// It wins over every read of the same key that started before.
  void set(QueryRequest<T> request, T data) {
    final key = request.key;
    _reads[key]?.isOverwritten = true;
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

  /// Shows that the visible data is about to be loaded again.
  void showReloading(QueryRequest<T> request) {
    final data = request.state.visibleData;
    if (data == null) return;
    _show(
      request,
      DataRefreshing(data, metadata: request.state.metadataOrNull),
    );
  }

  /// Detaches running reads, so that they change neither state nor caches.
  void abandon([bool Function(QueryKey key)? where]) {
    bool matches(QueryKey key) => where == null || where(key);
    for (final operation in _running) {
      if (matches(operation.key)) operation.isAbandoned = true;
    }
    _reads.removeWhere((key, _) => matches(key));
    _fetches.removeWhere((key, _) => matches(key));
  }

  Future<T> _readStored(
    QueryRequest<T> request, {
    required bool parameterChanged,
  }) {
    final key = request.key;
    final joined = _config.deduplicate ? _reads[key] : null;
    if (joined != null) return joined.future;

    final operation = _Operation<T>(key);
    _running.add(operation);
    _reads[key] = operation;
    return operation.future =
        _restoreOrLoad(
          request,
          operation,
          parameterChanged: parameterChanged,
        ).whenComplete(() {
          _running.remove(operation);
          if (identical(_reads[key], operation)) _reads.remove(key);
        });
  }

  Future<T> _restoreOrLoad(
    QueryRequest<T> request,
    _Operation<T> operation, {
    required bool parameterChanged,
  }) async {
    final key = request.key;
    final entry = await _stored.restore(
      key,
      isCurrent: () => !operation.isAbandoned && !operation.isOverwritten,
      allowExpired: _keepsStaleData,
    );
    if (operation.isAbandoned) {
      throw TrooperCancelledException(
        message:
            'The read of ${key.describe()} was invalidated or disposed '
            'before it finished.',
      );
    }
    if (operation.isOverwritten) {
      final written = _cache.getEntry<T>(key);
      if (written != null) return written.data;
    }
    if (entry != null) {
      _cache.putEntry(key, entry);
      _reportHit(key, entry.metadata, isFresh: entry.isFresh);
      if (!entry.isFresh) {
        return _revalidate(request, entry.data, entry.metadata);
      }
      _show(request, DataLoaded(entry.data, metadata: entry.metadata));
      return entry.data;
    }
    return _load(
      request,
      forceRefresh: false,
      parameterChanged: parameterChanged,
    );
  }

  /// Serves [data] at once and refreshes it in the background.
  T _revalidate(QueryRequest<T> request, T data, DataMetadata metadata) {
    if (_telemetry.hasListeners) {
      _telemetry.emit(SWRTriggeredEvent(request.key));
    }
    _show(request, DataRefreshing(data, metadata: metadata));
    _fetch(request, forceRefresh: false, staleData: data).ignore();
    return data;
  }

  /// Fetches from the source and shows that it is loading.
  Future<T> _load(
    QueryRequest<T> request, {
    required bool forceRefresh,
    required bool parameterChanged,
  }) {
    final key = request.key;
    final entry = _cache.getEntry<T>(key);
    // Data of another parameter must not appear under this one.
    final shown = parameterChanged ? null : request.state;
    final staleData = entry?.data ?? shown?.visibleData;

    final joinsRefresh =
        !forceRefresh &&
        _config.deduplicate &&
        _fetches.containsKey(key) &&
        request.state.isLoading;
    if (!joinsRefresh || parameterChanged) {
      _show(
        request,
        staleData != null &&
                _keepsStaleData &&
                (forceRefresh || _config.hasCache)
            ? DataRefreshing(
                staleData,
                metadata: entry?.metadata ?? shown?.metadataOrNull,
              )
            : DataLoading<T>(),
      );
    }
    return _fetch(request, forceRefresh: forceRefresh, staleData: staleData);
  }

  /// Starts a fetch, or joins the one that is running for the same key.
  Future<T> _fetch(
    QueryRequest<T> request, {
    required bool forceRefresh,
    required T? staleData,
  }) {
    final key = request.key;
    final previous = _fetches[key];
    if (previous != null && !forceRefresh && _config.deduplicate) {
      return previous.future;
    }

    final operation = _Operation<T>(key);
    if (_config.conflictPolicy == QueryConflictPolicy.forward) {
      previous?.replacement = operation;
    }
    _running.add(operation);
    _fetches[key] = operation;
    return operation.future = _runFetch(
      request,
      operation,
      forceRefresh: forceRefresh,
      staleData: staleData,
    );
  }

  Future<T> _runFetch(
    QueryRequest<T> request,
    _Operation<T> operation, {
    required bool forceRefresh,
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
        deduplicate: _config.deduplicate,
        conflictPolicy: _config.conflictPolicy,
        timeout: _config.timeout,
        retryPolicy: _config.retryPolicy,
        action: request.fetch,
      );
      stopwatch.stop();

      final replacement = operation.replacement;
      if (replacement != null) {
        // The newer request updates state and caches and runs the side effects.
        result = await replacement.future;
      } else {
        result = await request.transform(result);
        if (!operation.isAbandoned) {
          if (claim()) {
            final metadata = _putCache(key, result, DataSource.network);
            _stored.save(key, result, stopwatch: stopwatch);
            _show(request, DataLoaded(result, metadata: metadata));
          }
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
              DataError<T>(error, stackTrace: stackTrace, staleData: staleData),
            );
          }
        }
        request.onError(error, stackTrace);
      }
      rethrow;
    } finally {
      claim();
      _running.remove(operation);
      if (identical(_fetches[key], operation)) _fetches.remove(key);
    }
  }

  /// Ends the loading state of a cancelled request that nothing replaced.
  void _restoreAfterCancel(QueryRequest<T> request, _Operation<T> cancelled) {
    final isReplaced = _running.any(
      (other) =>
          !identical(other, cancelled) &&
          !other.isAbandoned &&
          other.key.matchesNameAndKey(
            name: cancelled.key.name,
            entityKey: cancelled.key.key,
          ),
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
  _Operation(this.key);

  final QueryKey key;

  /// Completes with what every caller of this operation receives.
  late final Future<T> future;

  /// The query was invalidated or disposed; the outcome must not be applied.
  bool isAbandoned = false;

  /// A newer value was set while the storage read was running.
  bool isOverwritten = false;

  /// The newer request that took over the callers of this one.
  _Operation<T>? replacement;
}
