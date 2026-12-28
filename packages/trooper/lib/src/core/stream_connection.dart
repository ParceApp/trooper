import 'dart:async';

import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/state/visible_data.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';
import 'package:trooper/types/parameter.dart';

/// What a [StreamConnection] needs to know about its trooper.
///
/// `StreamTrooper` has one connection, `KeyedStreamTrooper` one per entity
/// key. Both share the connection logic and differ only in their source.
abstract interface class StreamSource<T, P extends Parameter> {
  /// The configuration of the trooper.
  TrooperConfig get config;

  /// The L1 cache.
  CacheStore get cache;

  /// The event bus.
  TelemetryHub get telemetry;

  /// The L2 values.
  StoredValues<T> get stored;

  /// Whether to stay connected without watchers.
  bool get keepAlive;

  /// Whether a refresh asks the open connection for data instead of waiting.
  bool get canRefresh;

  /// The visible state.
  StatefulData<T> get state;
  set state(StatefulData<T> value);

  /// Emits the visible state.
  StatefulStream<T> get states;

  /// Identifies the stream for [parameter].
  QueryKey keyOf(P parameter);

  /// Opens the upstream.
  FutureOr<Stream<T>> open(P parameter, TrooperCancelToken token);

  /// Runs `onConnect`.
  FutureOr<void> onConnect(P parameter, TrooperCancelToken token);

  /// Runs `onRefresh`.
  FutureOr<void> onRefresh(P parameter);

  /// Runs `onDisconnect`.
  FutureOr<void> onDisconnect();

  /// Applies `transformRequestResult`, or `null` without one.
  FutureOr<T> Function(T data, P parameter)? get transform;

  /// Runs the `onRequestStarted` side effect.
  void onStarted(P parameter);

  /// Runs the `onData` side effect.
  void onData(T data, P parameter);

  /// Runs the `onError` side effect.
  void onError(Object error, StackTrace stackTrace, P parameter);
}

/// The connection to one push stream, shared by everyone who watches or reads.
final class StreamConnection<T, P extends Parameter> {
  /// Creates a closed connection for [_source].
  StreamConnection(this._source);

  final StreamSource<T, P> _source;

  /// Set from connecting until disconnected or done.
  TrooperCancelToken? _token;
  StreamSubscription<T>? _subscription;
  P? _parameter;

  /// The parameter that the visible data belongs to.
  P? _shownParameter;

  /// A record, because the data itself may be `null`.
  (T,)? _lastData;

  int _watchers = 0;
  int _pendingReads = 0;
  final Set<_Reader<T>> _readers = {};

  /// Whether [connect] asked for a connection that stays without watchers.
  bool _isHeld = false;
  bool _resumes = false;
  bool _isDisconnecting = false;

  /// Counts [forget] and [writeState], to notice them after a storage read.
  int _forgotten = 0;
  int _written = 0;
  bool _isDisposed = false;

  /// Whether the upstream is open or being opened.
  bool get isConnected => _token != null;

  /// Whether the connection was closed by [pause] and waits for [resume].
  bool get isPaused => _resumes;

  /// Whether someone watches.
  bool get hasWatchers => _watchers > 0;

  /// Whether nobody uses this connection, so that it can be dropped.
  bool get isUnused =>
      !isConnected && !hasWatchers && _pendingReads == 0 && !_resumes;

  /// Whether anything but a pending read wants the connection.
  bool get _isWanted => hasWatchers || _isHeld || _source.keepAlive;

  bool get _keepsStaleData =>
      _source.config.stalePolicy == StalePolicy.keepStaleWhileRevalidate;

  /// Opens the connection until it is closed or its last watcher leaves.
  Future<void> connect(P parameter) {
    _isHeld = true;
    return _connect(parameter);
  }

  Future<void> _connect(P parameter) async {
    if (_isDisposed || (isConnected && _parameter == parameter)) return;

    _release(reason: 'Stream reconnected').ignore();
    final token = _token = TrooperCancelToken();
    _parameter = parameter;
    _resumes = false;

    final key = _source.keyOf(parameter);
    // Only waits for storage, so a synchronous source connects right away.
    final showing = _showWhileConnecting(key, parameter, token);
    if (showing is Future) await showing;
    if (token.isCancelled) return;

    if (_source.telemetry.hasListeners) {
      _source.telemetry.emit(RequestStartedEvent(key));
    }
    _source.onStarted(parameter);

    try {
      final preparing = _source.onConnect(parameter, token);
      if (preparing is Future) await preparing;
      if (token.isCancelled) return;

      final opening = _source.open(parameter, token);
      final upstream = opening is Future<Stream<T>> ? await opening : opening;
      if (token.isCancelled) return;

      _subscribe(upstream, key, parameter);
    } catch (error, stackTrace) {
      if (token.isCancelled) return;
      _token = null;
      token.cancel(reason: 'Stream failed to open');
      _handleError(error, stackTrace, key, parameter);
    }
  }

  /// Shows known data, or loading, until the upstream delivers.
  ///
  /// Completes synchronously unless storage has to be read.
  FutureOr<void> _showWhileConnecting(
    QueryKey key,
    P parameter,
    TrooperCancelToken token,
  ) {
    // Data of another parameter must not appear under this one.
    final isShown = _shownParameter == null || _shownParameter == parameter;
    if (!isShown) _lastData = null;
    _shownParameter = parameter;

    final shown = _source.state;
    final known = shown is DataLoaded<T> ? (shown.data,) : _lastData;
    if (known case (final data,) when isShown) {
      _source.state = _keepsStaleData
          ? DataRefreshing(data, metadata: shown.metadataOrNull)
          : DataLoading<T>();
      return null;
    }
    if (!_source.config.hasCache || !_source.stored.isEnabledFor(key)) {
      _source.state = DataLoading<T>();
      return null;
    }
    if (!isShown) _source.state = DataLoading<T>();
    return _showStored(key, token);
  }

  Future<void> _showStored(QueryKey key, TrooperCancelToken token) async {
    final written = _written;
    bool isCurrent() => !token.isCancelled && written == _written;
    final entry = await _source.stored.restore(
      key,
      isCurrent: isCurrent,
      allowExpired: _keepsStaleData,
    );
    if (!isCurrent()) return;
    if (entry == null) {
      _source.state = DataLoading<T>();
      return;
    }
    _source.cache.putEntry(key, entry);
    _source.state = entry.isFresh
        ? DataLoaded(entry.data, metadata: entry.metadata)
        : DataRefreshing(entry.data, metadata: entry.metadata);
    if (entry.isFresh) _completeReaders(entry.data, isStored: true);
  }

  void _subscribe(Stream<T> upstream, QueryKey key, P parameter) {
    final transform = _source.transform;
    // asyncMap keeps the order of events and turns failures into error events.
    final events = transform == null
        ? upstream
        : upstream.asyncMap((data) => transform(data, parameter));
    _subscription = events.listen(
      (data) => _handleData(data, key, parameter),
      onError: (Object error, StackTrace stackTrace) =>
          _handleError(error, stackTrace, key, parameter),
      onDone: _handleDone,
      cancelOnError: false,
    );
  }

  void _handleData(T data, QueryKey key, P parameter) {
    _lastData = (data,);
    _shownParameter = parameter;
    _source.state = DataLoaded(
      data,
      metadata: _putCache(key, data, DataSource.network),
    );
    _source.stored.save(key, data);
    if (_source.telemetry.hasListeners) {
      _source.telemetry.emit(
        RequestCompletedEvent(
          key,
          duration: Duration.zero,
          source: DataSource.network,
        ),
      );
    }
    _source.onData(data, parameter);
    _completeReaders(data);
  }

  void _handleError(
    Object error,
    StackTrace stackTrace,
    QueryKey key,
    P parameter,
  ) {
    // Data of another parameter must not appear under this one.
    final isShown = _shownParameter == parameter;
    if (!isShown) _lastData = null;
    _shownParameter = parameter;
    _source.state = DataError<T>(
      error,
      stackTrace: stackTrace,
      // After a reconnect that discards old data, only new data is visible.
      staleData: isShown
          ? _source.state.visibleData ??
                (_keepsStaleData ? _lastData?.$1 : null)
          : null,
    );
    if (_source.telemetry.hasListeners) {
      _source.telemetry.emit(
        RequestErrorEvent(
          key,
          error: error,
          duration: Duration.zero,
          stackTrace: stackTrace,
        ),
      );
    }
    _source.onError(error, stackTrace, parameter);
    _failReaders(error, stackTrace);
  }

  /// The upstream ended by itself.
  void _handleDone() {
    _subscription = null;
    _token?.cancel(reason: 'Stream closed');
    _token = null;
    _isHeld = false;
    const error = TrooperCancelledException(
      message: 'Stream closed before data was received',
    );
    if (_source.state is DataLoading<T>) {
      _source.state = DataError<T>(error);
    } else {
      _endLoading();
    }
    _failReaders(error, StackTrace.current);
  }

  /// Closes the connection and waits for the upstream to finish.
  ///
  /// Completes with the error of a failing `onDisconnect`, after closing.
  Future<void> disconnect() {
    letGo();
    return _disconnect(reason: 'Stream disconnected');
  }

  /// Forgets that [connect] or [pause] want the connection to be open.
  void letGo() {
    _isHeld = false;
    _resumes = false;
  }

  /// Closes the connection without waiting, reporting errors to the zone.
  void _close({required String reason, bool endLoading = true}) {
    _disconnect(
      reason: reason,
      endLoading: endLoading,
    ).then((_) {}, onError: Zone.current.handleUncaughtError);
  }

  Future<void> _disconnect({
    required String reason,
    bool endLoading = true,
  }) async {
    if (!isConnected || _isDisconnecting) return;
    _isDisconnecting = true;
    // First, so that it can still use the connection, e.g. to unsubscribe.
    final hook = Future.sync(_source.onDisconnect);
    _isDisconnecting = false;
    final closed = _release(reason: reason);
    if (endLoading) _endLoading();
    await Future.wait([closed, hook]);
  }

  /// Frees the upstream and ends waiting reads as cancelled.
  Future<void> _release({required String reason}) async {
    final token = _token;
    final subscription = _subscription;
    _token = null;
    _subscription = null;
    token?.cancel(reason: reason);
    if (token != null) {
      _failReaders(
        TrooperCancelledException(message: reason),
        StackTrace.current,
      );
    }
    await subscription?.cancel();
  }

  /// Nothing loads any more, so the state must not say so.
  void _endLoading() {
    switch (_source.state) {
      case DataRefreshing<T>(:final data, :final metadata):
        _source.state = DataLoaded(data, metadata: metadata);
      case DataLoading<T>():
        _source.state = DataInitial<T>();
      default:
    }
  }

  /// Reads the value for [parameter], connecting if necessary.
  Future<T> read(P parameter, {required bool forceRefresh}) async {
    _pendingReads++;
    try {
      if (!forceRefresh && _source.config.hasCache) {
        final known = await _readCaches(parameter);
        if (known != null) return known.data;
      }
      return await _readConnection(parameter, forceRefresh: forceRefresh);
    } finally {
      _pendingReads--;
      if (_pendingReads == 0 && !_isWanted) {
        _close(reason: 'Stream disconnected after the read');
      }
    }
  }

  Future<DataLoaded<T>?> _readCaches(P parameter) async {
    final key = _source.keyOf(parameter);
    final entry = _source.cache.getEntry<T>(key);
    if (entry != null) return entry.isFresh ? DataLoaded(entry.data) : null;
    if (isConnected || !_source.stored.isEnabledFor(key)) return null;

    final written = _written;
    final forgotten = _forgotten;
    final stored = await _source.stored.restore(
      key,
      isCurrent: () => written == _written && forgotten == _forgotten,
      allowExpired: _keepsStaleData,
    );
    if (_isDisposed || forgotten != _forgotten) {
      throw TrooperCancelledException(
        message:
            'The read of ${key.describe()} was invalidated or disposed '
            'before it finished.',
      );
    }
    final newer = _source.cache.getEntry<T>(key);
    if (newer != null && newer.isFresh) return DataLoaded(newer.data);
    if (stored == null) return null;

    _source.cache.putEntry(key, stored);
    // Someone may have connected meanwhile, maybe for another parameter.
    if (!isConnected) {
      _shownParameter = parameter;
      _source.state = stored.isFresh
          ? DataLoaded(stored.data, metadata: stored.metadata)
          : DataRefreshing(stored.data, metadata: stored.metadata);
    }
    return stored.isFresh ? DataLoaded(stored.data) : null;
  }

  Future<T> _readConnection(P parameter, {required bool forceRefresh}) async {
    final wasConnected = isConnected && _parameter == parameter;
    if (wasConnected && !forceRefresh && _shownParameter == parameter) {
      switch (_source.state) {
        case DataRefreshing<T>():
          break;
        case DataLoaded<T>(:final data):
          return data;
        case DataError<T>(:final error, :final stackTrace):
          Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
        default:
      }
    }

    // Ends reads of another parameter before this one starts to wait.
    if (!wasConnected) _release(reason: 'Stream reconnected').ignore();
    // Whoever connected wanted another parameter.
    if (_parameter != parameter) _isHeld = false;
    final reader = _Reader<T>(acceptsStored: !forceRefresh);
    final result = reader.result;
    // The refresh below may fail first; then nobody listens to the result.
    result.future.ignore();
    _readers.add(reader);
    try {
      await _connect(parameter);
      if (forceRefresh && _source.canRefresh && !result.isCompleted) {
        await _source.onRefresh(parameter);
      }
      return await result.future;
    } finally {
      _readers.remove(reader);
    }
  }

  void _completeReaders(T data, {bool isStored = false}) {
    for (final reader in List.of(_readers)) {
      if (isStored && !reader.acceptsStored) continue;
      _readers.remove(reader);
      reader.result.complete(data);
    }
  }

  void _failReaders(Object error, StackTrace stackTrace) {
    final readers = List.of(_readers);
    _readers.clear();
    for (final reader in readers) {
      reader.result.completeError(error, stackTrace);
    }
  }

  /// A view of the state that keeps the connection open while listened to.
  ///
  /// Connects for [initialParameter] at once if [eager], or on first listen.
  /// A listener that comes later uses the connection that [current] returns
  /// then, because this one may have been dropped.
  StatefulStream<T> watch({
    required P? initialParameter,
    required bool eager,
    StreamConnection<T, P> Function()? current,
  }) {
    if (eager && initialParameter != null) _connect(initialParameter).ignore();
    return StatefulStream<T>(
      Stream<StatefulData<T>>.multi(
        (listener) =>
            (current?.call() ?? this)._serve(listener, initialParameter),
        isBroadcast: true,
      ),
      currentStateProvider: () => _source.state,
    );
  }

  void _serve(
    MultiStreamController<StatefulData<T>> listener,
    P? initialParameter,
  ) {
    _watchers++;
    if (initialParameter != null) _connect(initialParameter).ignore();
    final subscription = _source.states.listen(
      listener.addSync,
      onError: listener.addErrorSync,
      onDone: listener.closeSync,
    );
    listener.onCancel = () {
      _watchers--;
      if (!hasWatchers && !_source.keepAlive) {
        letGo();
        // A pending read closes the connection when it is done.
        if (_pendingReads == 0) _close(reason: 'Stream has no watchers');
      }
      return subscription.cancel();
    };
  }

  /// Writes a value that was set from outside.
  void writeState(T data, P parameter) {
    final key = _source.keyOf(parameter);
    _written++;
    _lastData = (data,);
    _shownParameter = parameter;
    _source.state = DataLoaded(
      data,
      metadata: _putCache(key, data, DataSource.local),
    );
    if (_source.telemetry.hasListeners) {
      _source.telemetry.emit(DataSetEvent(key, source: DataSource.local));
    }
    _source.stored.save(key, data);
    _source.onData(data, parameter);
    if (_parameter == parameter) _completeReaders(data);
  }

  /// Closes the connection until [resume].
  void pause() {
    if (!isConnected) return;
    _close(reason: 'Stream paused');
    // A connection that only serves a read ends with that read.
    _resumes = _isWanted;
  }

  /// Opens the connection again that [pause] closed.
  void resume() {
    if (!_resumes) return;
    _resumes = false;
    final parameter = _parameter;
    if (parameter != null) _connect(parameter).ignore();
  }

  /// Connects again after an error, or if watchers have no connection.
  void recover() {
    final parameter = _parameter;
    if (parameter == null || _resumes) return;
    final isError = _source.state.isError;
    if (isConnected && isError) _close(reason: 'Stream reconnected');
    final isMissing = !isConnected && (hasWatchers || _source.keepAlive);
    if (isMissing || (isError && _isWanted)) {
      _connect(parameter).ignore();
    }
  }

  /// The parameter to connect with again after [forget], or `null` if nobody
  /// uses the connection.
  P? get parameterInUse {
    final isInUse = hasWatchers || (isConnected && _isWanted);
    return isInUse && !_resumes ? _parameter : null;
  }

  /// Whether the connection opens again after [forget], now or in [resume].
  bool get returnsAfterForget => _resumes || parameterInUse != null;

  /// Closes the connection and drops its data.
  ///
  /// With [keepState] the visible data stays until the next connection
  /// replaces it.
  void forget({required String reason, bool keepState = false}) {
    _forgotten++;
    if (!keepState) {
      _lastData = null;
      _shownParameter = null;
    }
    _close(reason: reason, endLoading: false);
  }

  /// Closes the connection for good. The visible state stays as it is.
  void dispose() {
    _isDisposed = true;
    _resumes = false;
    _close(reason: 'Stream trooper disposed', endLoading: false);
  }

  DataMetadata? _putCache(QueryKey key, T data, DataSource source) {
    final config = _source.config;
    if (!config.hasCache) return null;
    _source.cache.put<T>(
      key,
      data,
      timeToLive: config.timeToLive,
      source: source,
    );
    return _source.cache.getEntry<T>(key)?.metadata;
  }
}

/// A `get()` that waits for the next value.
final class _Reader<T> {
  _Reader({required this.acceptsStored});

  final Completer<T> result = Completer<T>();

  /// Whether a persisted value will do, which is not the case for a refresh.
  final bool acceptsStored;
}
