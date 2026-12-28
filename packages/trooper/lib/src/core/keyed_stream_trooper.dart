import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/core/stream_connection.dart';
import 'package:trooper/src/effects/trooper_keyed_side_effects.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/types/parameter.dart';

/// Factory signature for creating an upstream [Stream] for entity [key].
typedef KeyedStreamFactory<K, T, P> =
    FutureOr<Stream<T>> Function(
      K key,
      P parameter,
      TrooperCancelToken cancelToken,
    );

/// A [KeyedTrooper] managing dynamic collections of reactive, push-based data streams partitioned by key [K].
///
/// Use subscript `operator []` to acquire a bound [Accessor] for a specific entity.
///
/// Features:
/// - **Per-Key Push Streams**: Independently subscribes to upstream streams by key.
/// - **Bound Accessors**: Access single entries as standard [Accessor] instances.
/// - **Automatic Lifecycle**: Connects to upstream per-key streams on-demand and
///   disconnects when the last listener for that key unsubscribes (unless [keepAlive] is true).
/// - **Collection Observables**: Observe all entries via [watchAll], [watchKeys], and [currentDataMap].
/// - **Bi-Directional Support**: Optional [onConnect] and [onRefresh] hooks to send commands per key.
/// - **L1 Cache Integration**: Incoming live stream items populate the L1 cache.
///
/// ### Example:
/// ```dart
/// final roomChat = KeyedStreamTrooper<String, ChatMessage, ()>(
///   namespace: 'chat_rooms',
///   streamFactory: (roomId, _, cancelToken) => webSocket.joinRoom(roomId),
///   onRefresh: (roomId, _) => webSocket.send({'cmd': 'history', 'room': roomId}),
/// );
///
/// // Access single room stream via subscript operator:
/// final room101 = roomChat['room-101'];
/// room101.watch(()).dataStream.listen((message) {
///   print('New message in room 101: ${message.text}');
/// });
///
/// // Watch all active chat rooms:
/// roomChat.watchAll().listen((roomStates) {
///   print('Active rooms: ${roomStates.keys}');
/// });
/// ```
final class KeyedStreamTrooper<K extends Object, T, P extends Parameter>
    extends KeyedTrooper<K, T, P> {
  /// Creates a [KeyedStreamTrooper] with the specified [streamFactory].
  KeyedStreamTrooper({
    required super.namespace,
    required this.streamFactory,
    Persistence<T> this.persist = Persistence.none,
    this.onConnect,
    this.onRefresh,
    this.onDisconnect,
    super.config,
    super.sideEffects,
    this.keepAlive = false,
    super.cache,
    super.queryQueue,
    super.telemetry,
    super.releaseUnwatchedKeys,
  });

  /// Factory method for parameterless keyed streams.
  static KeyedStreamTrooper<K, T, ()> fromStream<K extends Object, T>({
    required String namespace,
    required FutureOr<Stream<T>> Function(K key) stream,
    Persistence<T> persist = Persistence.none,
    FutureOr<void> Function(K key, TrooperCancelToken cancelToken)? onConnect,
    FutureOr<void> Function(K key)? onRefresh,
    FutureOr<void> Function(K key)? onDisconnect,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, ()>? sideEffects,
    bool keepAlive = false,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool releaseUnwatchedKeys = false,
  }) => KeyedStreamTrooper<K, T, ()>(
    namespace: namespace,
    streamFactory: (key, _, _) => stream(key),
    persist: persist,
    onConnect: onConnect != null
        ? (key, _, token) => onConnect(key, token)
        : null,
    onRefresh: onRefresh != null ? (key, _) => onRefresh(key) : null,
    onDisconnect: onDisconnect,
    config: config,
    sideEffects: sideEffects,
    keepAlive: keepAlive,
    cache: cache,
    queryQueue: queryQueue,
    telemetry: telemetry,
    releaseUnwatchedKeys: releaseUnwatchedKeys,
  );

  /// Factory creating the upstream [Stream] for a given key.
  final KeyedStreamFactory<K, T, P> streamFactory;

  @internal
  @override
  final PersistenceOf<Function> persist;

  /// The codec of [persist], or `null` if the data is not persisted.
  @internal
  late final TrooperCodec<T>? codec = persist.codecFor<T>();

  /// Optional hook invoked when connecting to the upstream stream for an entity key.
  final FutureOr<void> Function(
    K key,
    P parameter,
    TrooperCancelToken cancelToken,
  )?
  onConnect;

  /// Optional hook invoked when refreshing data for an entity key via [refreshKey] or [getKey].
  final FutureOr<void> Function(K key, P parameter)? onRefresh;

  /// Optional hook invoked when the upstream stream is disconnected via [disconnectKey].
  final FutureOr<void> Function(K key)? onDisconnect;

  /// If `true`, the upstream subscription stays active even when no active listeners remain.
  final bool keepAlive;

  final Map<K, StreamConnection<T, P>> _connections = {};

  late final StoredValues<T> _stored = StoredValues<T>(this, codec);

  StreamConnection<T, P> _connectionOf(K key) => _connections.putIfAbsent(
    key,
    () => StreamConnection<T, P>(_KeyedStreamSource<K, T, P>(this, key)),
  );

  /// Whether an upstream subscription is currently active or connecting for [key].
  bool isConnectedKey(K key) => _connections[key]?.isConnected ?? false;

  /// Subscript operator to acquire a bound [Accessor] targeting [key].
  @override
  Accessor<T, P> operator [](K key) =>
      _KeyedStreamBoundAccessor<K, T, P>(this, key);

  /// Manually connects to the upstream stream for [key] using [parameter].
  Future<void> connectKey(K key, P parameter) async {
    ensureNotDisposed('connectKey');
    recordParam(key, parameter);
    await _connectionOf(key).connect(parameter);
  }

  @override
  bool canReleaseKey(K key) =>
      super.canReleaseKey(key) && (_connections[key]?.isUnused ?? true);

  @override
  void releaseKeyState(K key) {
    _connections.remove(key);
    super.releaseKeyState(key);
  }

  /// Disconnects the upstream stream for [key].
  ///
  /// A [getKey] that still waits for data fails with a
  /// [TrooperCancelledException].
  Future<void> disconnectKey(K key) async => _connections[key]?.disconnect();

  /// Connects to the upstream stream for multiple [keys] using [parameter].
  Future<void> connectKeys(Iterable<K> keys, P parameter) =>
      Future.wait(keys.map((k) => connectKey(k, parameter)));

  /// Disconnects the upstream stream subscriptions for multiple [keys].
  Future<void> disconnectKeys(Iterable<K> keys) =>
      Future.wait(keys.map(disconnectKey));

  /// Watches state updates for a single [key], managing automatic connection.
  StatefulStream<T> watchKey(K key, {P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watchKey');
    final connection = _connectionOf(key);
    return connection.watch(
      initialParameter: initialParameter,
      eager: eager,
      current: () => isDisposed ? connection : _connectionOf(key),
    );
  }

  /// Reads the value for [key], returning immediately from cache if fresh,
  /// or waiting for the next upstream stream event.
  Future<T> getKey(K key, P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('getKey');
    recordParam(key, parameter);
    try {
      return await _connectionOf(
        key,
      ).read(parameter, forceRefresh: forceRefresh);
    } finally {
      releaseIfUnused(key);
    }
  }

  /// Triggers reading or hydrating data for [key] without awaiting the result.
  void triggerKey(K key, P parameter, {bool forceRefresh = false}) {
    ensureNotDisposed('triggerKey');
    getKey(key, parameter, forceRefresh: forceRefresh).ignore();
  }

  /// Refreshes the value for [key] by reconnecting and awaiting the next fresh event.
  Future<T> refreshKey(K key, P parameter) =>
      getKey(key, parameter, forceRefresh: true);

  @override
  Future<Map<K, T>> getAll(
    Iterable<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) async {
    final keyList = keys.toList();
    final results = await Future.wait(
      keyList.map((k) => getKey(k, parameter, forceRefresh: forceRefresh)),
    );
    return Map<K, T>.fromIterables(keyList, results);
  }

  @override
  Future<Map<K, T>> refreshKeys(Iterable<K> keys, P parameter) =>
      getAll(keys, parameter, forceRefresh: true);

  @override
  void triggerKeys(Iterable<K> keys, P parameter, {bool forceRefresh = false}) {
    for (final k in keys) {
      triggerKey(k, parameter, forceRefresh: forceRefresh);
    }
  }

  /// Manually sets data for [key] in cache and stream, returning the set [data].
  T setKey(K key, T data, P parameter) {
    ensureNotDisposed('setKey');
    recordParam(key, parameter);
    _connectionOf(key).writeState(data, parameter);
    return data;
  }

  bool get _keepsStaleData =>
      config.stalePolicy == StalePolicy.keepStaleWhileRevalidate;

  /// Drops cached and persisted data of [key] and disconnects it.
  ///
  /// While the key is in use, it connects again. The old data stays visible as
  /// [DataRefreshing] until then, unless the [TrooperConfig.stalePolicy]
  /// discards stale data.
  @override
  void invalidateKey(K key) => invalidateKeys([key]);

  @override
  void invalidateKeys(Iterable<K> keys) {
    if (isDisposed) return;
    final all = keys.toSet();
    final inUse = _parametersInUse(all);
    purgeKeys(all, keepStateOf: _keepsStaleData ? _returning(all) : const {});
    inUse.forEach((key, parameter) => connectKey(key, parameter).ignore());
  }

  /// Those [keys] that connect again after an invalidation, now or later.
  Set<K> _returning(Iterable<K> keys) => {
    for (final key in keys)
      if (_connections[key]?.returnsAfterForget ?? false) key,
  };

  /// The parameters of those [keys] that someone uses.
  Map<K, P> _parametersInUse(Iterable<K> keys) => {
    for (final key in keys) key: ?_connections[key]?.parameterInUse,
  };

  /// Drops cached and persisted data of all keys and disconnects them.
  ///
  /// Keys in use connect again, see [invalidateKey].
  @override
  void invalidate() {
    if (!isDisposed) _reconnect(keepState: _keepsStaleData);
  }

  void _reconnect({required bool keepState}) {
    final inUse = _parametersInUse(_connections.keys);
    purge(keepStateOf: keepState ? _returning(_connections.keys) : const {});
    inUse.forEach((key, parameter) => connectKey(key, parameter).ignore());
  }

  @internal
  @override
  void purgeKeys(Set<K> keys, {Set<Object> keepStateOf = const {}}) {
    for (final key in keys) {
      _connections[key]?.forget(
        reason: 'Stream invalidated',
        keepState: keepStateOf.contains(key),
      );
    }
    super.purgeKeys(keys, keepStateOf: keepStateOf);
  }

  @internal
  @override
  void purge({Set<Object> keepStateOf = const {}}) {
    for (final MapEntry(:key, value: connection)
        in _connections.entries.toList()) {
      connection.forget(
        reason: 'Stream invalidated',
        keepState: keepStateOf.contains(key),
      );
    }
    super.purge(keepStateOf: keepStateOf);
  }

  void _dropConnection(K key) {
    final connection = _connections[key];
    if (connection == null) return;
    connection
      ..letGo()
      ..forget(reason: 'Stream key removed');
    // Remaining watchers keep using it when the key connects again.
    if (!connection.hasWatchers) {
      connection.dispose();
      _connections.remove(key);
    }
  }

  @override
  Future<void> removeKeys(Iterable<K> keys) async {
    if (isDisposed) return;
    final all = keys.toSet()..forEach(_dropConnection);
    await super.removeKeys(all);
  }

  @override
  Future<void> clear() async {
    if (isDisposed) return;
    _connections.keys.toList().forEach(_dropConnection);
    await super.clear();
  }

  @override
  void pause() {
    if (isDisposed) return;
    super.pause();
    for (final connection in _connections.values.toList()) {
      connection.pause();
    }
  }

  @override
  FutureOr<void> resume() {
    if (isDisposed) return null;
    super.resume();
    for (final connection in _connections.values.toList()) {
      connection.resume();
    }
  }

  @override
  FutureOr<void> recover() {
    if (isDisposed) return null;
    for (final connection in _connections.values.toList()) {
      connection.recover();
    }
  }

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
    for (final connection in _connections.values.toList()) {
      connection.dispose();
    }
    _connections.clear();
    return super.dispose();
  }
}

/// Connects one key of a [KeyedStreamTrooper] to its [StreamConnection].
final class _KeyedStreamSource<K extends Object, T, P extends Parameter>
    implements StreamSource<T, P> {
  _KeyedStreamSource(this._trooper, this._key);

  final KeyedStreamTrooper<K, T, P> _trooper;
  final K _key;

  @override
  StoredValues<T> get stored => _trooper._stored;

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
  StatefulData<T> get state => _trooper.stream.stateOf(_key);

  @override
  set state(StatefulData<T> value) => _trooper.stream.emit(_key, value);

  @override
  StatefulStream<T> get states => _trooper.stream.streamOf(_key);

  @override
  QueryKey keyOf(P parameter) => _trooper.buildQueryKey(_key, parameter);

  @override
  FutureOr<Stream<T>> open(P parameter, TrooperCancelToken token) {
    // A watchKey() connects without going through the trooper.
    _trooper.recordParam(_key, parameter);
    return _trooper.streamFactory(_key, parameter, token);
  }

  @override
  FutureOr<void> onConnect(P parameter, TrooperCancelToken token) =>
      _trooper.onConnect?.call(_key, parameter, token);

  @override
  FutureOr<void> onRefresh(P parameter) =>
      _trooper.onRefresh?.call(_key, parameter);

  @override
  FutureOr<void> onDisconnect() => _trooper.onDisconnect?.call(_key);

  @override
  FutureOr<T> Function(T data, P parameter)? get transform {
    final transform = _trooper.sideEffects?.transformRequestResult;
    return transform == null
        ? null
        : (data, parameter) => transform(_key, data, parameter);
  }

  @override
  void onStarted(P parameter) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onRequestStarted?.call(_key, parameter),
  );

  @override
  void onData(T data, P parameter) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onData?.call(_key, data, parameter),
  );

  @override
  void onError(Object error, StackTrace stackTrace, P parameter) =>
      _trooper.runSideEffect(
        () => _trooper.sideEffects?.onError?.call(
          _key,
          error,
          stackTrace,
          parameter,
        ),
      );
}

class _KeyedStreamBoundAccessor<K extends Object, T, P extends Parameter>
    implements Accessor<T, P> {
  const _KeyedStreamBoundAccessor(this._parent, this._key);
  final KeyedStreamTrooper<K, T, P> _parent;
  final K _key;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _KeyedStreamBoundAccessor<K, T, P> &&
          identical(other._parent, _parent) &&
          other._key == _key;

  @override
  int get hashCode => Object.hash(_parent, _key);

  @override
  StatefulStream<T> get stream => _parent.stream.streamOf(_key);

  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) =>
      _parent.watchKey(_key, initialParameter: initialParameter, eager: eager);

  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) =>
      _parent.getKey(_key, parameter, forceRefresh: forceRefresh);

  @override
  void trigger(P parameter, {bool forceRefresh = false}) =>
      _parent.triggerKey(_key, parameter, forceRefresh: forceRefresh);

  @override
  Future<T> refresh(P parameter) => _parent.refreshKey(_key, parameter);

  @override
  StatefulData<T> current() => _parent.currentKey(_key);

  @override
  T? currentData() => _parent.currentKeyData(_key);

  @override
  void invalidate() => _parent.invalidateKey(_key);
}
