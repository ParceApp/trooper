import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/stream_connection.dart';
import 'package:trooper/src/core/trooper.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/types/parameter.dart';

/// Function signature for creating an upstream push stream.
///
/// Can return a [Stream] directly or a [Future] completing with a [Stream]
/// for asynchronous connection setup, authentication, or handshakes.
typedef StreamFactory<T, P extends Parameter> =
    FutureOr<Stream<T>> Function(P parameter, TrooperCancelToken cancelToken);

/// A Trooper managing a reactive, push-based data stream.
///
/// Designed for live sources such as WebSockets, Server-Sent Events (SSE),
/// Bluetooth LE notifications, device sensors, or Firebase Realtime feeds.
///
/// Features:
/// - **Automatic Lifecycle**: Connects to upstream stream on-demand when watched,
///   and disconnects when the last listener unsubscribes (unless [keepAlive] is true).
/// - **Stateful Replay**: New subscribers immediately receive the latest emitted state.
/// - **L1 Cache Integration**: Incoming data updates [cache], accessible synchronously via [currentData].
/// - **Async Get**: [get] returns the latest data immediately or awaits the next stream event.
/// - **Bi-Directional Support**: Optional [onConnect] and [onRefresh] hooks to send commands over the stream.
/// - **Comprehensive SideEffects**: Lifecycle callbacks on connection, data, error, and completion.
///
/// ### Example:
/// ```dart
/// final cryptoTicker = StreamTrooper<double, (String symbol,)>(
///   namespace: 'crypto_ticker',
///   streamFactory: (param, cancelToken) => webSocket.subscribeToTicker(param.$1),
///   onRefresh: (param) => webSocket.send({'cmd': 'poll', 'symbol': param.$1}),
/// );
///
/// // Watch live price updates:
/// cryptoTicker.watch(('BTC',)).dataStream.listen((price) {
///   print('Live BTC price: $price');
/// });
/// ```
final class StreamTrooper<T, P extends Parameter> extends Trooper<T, P> {
  /// Creates a [StreamTrooper] with the provided [streamFactory].
  StreamTrooper({
    required super.namespace,
    required this.streamFactory,
    Persistence<T> this.persist = Persistence.none,
    this.onConnect,
    this.onRefresh,
    this.onDisconnect,
    super.config,
    super.sideEffects,
    super.cache,
    super.queryQueue,
    super.telemetry,
    this.keepAlive = false,
    bool autoConnect = false,
    super.initialState,
  }) {
    // If autoConnect is requested and P is the empty record (), connect immediately
    if (autoConnect && const () is P) {
      connect(const () as P).ignore();
    }
  }

  /// Factory method for parameterless streams.
  static StreamTrooper<T, ()> fromStream<T>({
    required String namespace,
    required FutureOr<Stream<T>> Function() stream,
    Persistence<T> persist = Persistence.none,
    FutureOr<void> Function(TrooperCancelToken cancelToken)? onConnect,
    FutureOr<void> Function()? onRefresh,
    FutureOr<void> Function()? onDisconnect,
    TrooperConfig? config,
    TrooperSideEffects<T, ()>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool keepAlive = false,
    bool autoConnect = false,
    StatefulData<T> initialState = const DataInitial(),
  }) => StreamTrooper<T, ()>(
    namespace: namespace,
    streamFactory: (_, _) => stream(),
    persist: persist,
    onConnect: onConnect != null ? (_, token) => onConnect(token) : null,
    onRefresh: onRefresh != null ? (_) => onRefresh() : null,
    onDisconnect: onDisconnect,
    config: config,
    sideEffects: sideEffects,
    cache: cache,
    queryQueue: queryQueue,
    telemetry: telemetry,
    keepAlive: keepAlive,
    autoConnect: autoConnect,
    initialState: initialState,
  );

  /// Factory creating the upstream [Stream].
  final StreamFactory<T, P> streamFactory;

  @internal
  @override
  final PersistenceOf<Function> persist;

  /// The codec of [persist], or `null` if the data is not persisted.
  @internal
  late final TrooperCodec<T>? codec = persist.codecFor<T>();

  /// Optional hook invoked when connecting to the upstream stream.
  ///
  /// Useful for sending initial subscription frames, authentication, or starting monitoring.
  final FutureOr<void> Function(P parameter, TrooperCancelToken cancelToken)?
  onConnect;

  /// Optional hook invoked when refreshing data via [refresh] or [get].
  ///
  /// Useful for requesting immediate snapshots or polling fresh data over an active socket.
  final FutureOr<void> Function(P parameter)? onRefresh;

  /// Optional hook invoked when the upstream stream is disconnected via [disconnect].
  ///
  /// Useful for sending unsubscribe frames or cleaning up resources on the server side.
  final FutureOr<void> Function()? onDisconnect;

  /// If `true`, the upstream subscription stays active even when no active listeners remain.
  /// If `false` (default), the upstream stream cancels when the last listener unsubscribes.
  final bool keepAlive;

  late final StreamConnection<T, P> _connection = StreamConnection<T, P>(
    _TrooperStreamSource<T, P>(this),
  );

  /// Whether upstream streaming is temporarily paused via [pause].
  bool get isPaused => _connection.isPaused;

  /// Whether an upstream subscription is currently active or connecting.
  bool get isConnected => _connection.isConnected;

  /// Manually connects to the upstream stream using [parameter].
  ///
  /// Does nothing if it is connected with an equal parameter. Another
  /// parameter replaces the connection.
  Future<void> connect(P parameter) async {
    ensureNotDisposed('connect');
    recordParam(parameter);
    await _connection.connect(parameter);
  }

  /// Disconnects the upstream stream subscription and cancels the associated
  /// [TrooperCancelToken].
  ///
  /// A [get] that still waits for data fails with a
  /// [TrooperCancelledException].
  Future<void> disconnect() => _connection.disconnect();

  /// Watches the state and connects for [initialParameter].
  ///
  /// The connection opens on the first listener (at once if [eager]) and closes
  /// with the last one, unless [keepAlive] is set.
  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watch');
    return _connection.watch(initialParameter: initialParameter, eager: eager);
  }

  /// Returns the cached value, or the next one that the stream delivers.
  ///
  /// Fails with a [TrooperCancelledException] if the stream closes or
  /// disconnects before that.
  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('get');
    recordParam(parameter);
    return _connection.read(parameter, forceRefresh: forceRefresh);
  }

  @override
  Future<T> refresh(P parameter) => get(parameter, forceRefresh: true);

  /// Shows [data] as an event of the stream for [parameter],
  /// stores it and returns it.
  T set(T data, P parameter) {
    ensureNotDisposed('set');
    recordParam(parameter);
    _connection.writeState(data, parameter);
    return data;
  }

  /// Drops cached and persisted data and disconnects from the upstream.
  ///
  /// While the stream is in use, it connects again. The old data stays visible
  /// as [DataRefreshing] until then, unless the [TrooperConfig.stalePolicy]
  /// discards stale data.
  @override
  void invalidate() {
    if (isDisposed) return;
    _reconnect(
      keepState: config.stalePolicy == StalePolicy.keepStaleWhileRevalidate,
    );
  }

  void _reconnect({required bool keepState}) {
    final parameter = _connection.parameterInUse;
    purge(keepState: keepState && _connection.returnsAfterForget);
    if (parameter != null) connect(parameter).ignore();
  }

  /// Deletes all data and disconnects, even if someone watches.
  @override
  void clear() {
    if (isDisposed) return;
    _connection.letGo();
    super.clear();
  }

  @internal
  @override
  void purge({bool keepState = false}) {
    _connection.forget(reason: 'Stream invalidated', keepState: keepState);
    super.purge(keepState: keepState);
  }

  /// Temporarily disconnects the upstream stream (e.g. app sent to background).
  @override
  void pause() {
    if (isDisposed) return;
    super.pause();
    _connection.pause();
  }

  /// Resumes the upstream connection if it was closed by [pause].
  @override
  FutureOr<void> resume() {
    if (isDisposed) return null;
    super.resume();
    _connection.resume();
  }

  /// Reconnects the upstream stream if disconnected or in an error state.
  @override
  FutureOr<void> recover() {
    if (!isDisposed) _connection.recover();
  }

  /// Purges cache and re-establishes upstream connection with updated dependencies.
  @override
  FutureOr<void> didChangeDependencies() {
    if (isDisposed) return null;
    if (config.refreshAfterChangeDependencies) {
      _reconnect(keepState: false);
    } else {
      purge();
    }
  }

  @override
  Future<void> dispose() {
    _connection.dispose();
    return super.dispose();
  }
}

/// Connects a [StreamTrooper] to its [StreamConnection].
final class _TrooperStreamSource<T, P extends Parameter>
    implements StreamSource<T, P> {
  _TrooperStreamSource(this._trooper);

  final StreamTrooper<T, P> _trooper;

  @override
  late final StoredValues<T> stored = StoredValues<T>(_trooper, _trooper.codec);

  @override
  TrooperConfig get config => _trooper.config;

  @override
  CacheStore get cache => _trooper.cache;

  @override
  TelemetryHub get telemetry => _trooper.telemetry;

  @override
  bool get keepAlive => _trooper.keepAlive;

  @override
  bool get canRefresh => _trooper.onRefresh != null;

  @override
  StatefulData<T> get state => _trooper.streamController.currentState;

  @override
  set state(StatefulData<T> value) => _trooper.streamController.emit(value);

  @override
  StatefulStream<T> get states => _trooper.streamController.stream;

  @override
  QueryKey keyOf(P parameter) => _trooper.buildQueryKey(parameter);

  @override
  FutureOr<Stream<T>> open(P parameter, TrooperCancelToken token) {
    // A watch() connects without going through the trooper.
    _trooper.recordParam(parameter);
    return _trooper.streamFactory(parameter, token);
  }

  @override
  FutureOr<void> onConnect(P parameter, TrooperCancelToken token) =>
      _trooper.onConnect?.call(parameter, token);

  @override
  FutureOr<void> onRefresh(P parameter) => _trooper.onRefresh?.call(parameter);

  @override
  FutureOr<void> onDisconnect() => _trooper.onDisconnect?.call();

  @override
  FutureOr<T> Function(T data, P parameter)? get transform =>
      _trooper.sideEffects?.transformRequestResult;

  @override
  void onStarted(P parameter) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onRequestStarted?.call(parameter),
  );

  @override
  void onData(T data, P parameter) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onData?.call(data, parameter),
  );

  @override
  void onError(Object error, StackTrace stackTrace, P parameter) =>
      _trooper.runSideEffect(
        () => _trooper.sideEffects?.onError?.call(error, stackTrace, parameter),
      );
}
