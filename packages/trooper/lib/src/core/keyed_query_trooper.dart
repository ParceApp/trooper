import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/eager_watch.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/core/query_engine.dart';
import 'package:trooper/src/effects/trooper_keyed_side_effects.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/pagination/page_source.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/types/parameter.dart';

/// A query-based [KeyedTrooper] managing keyed collections of asynchronous resources.
///
/// Each unique key [K] maintains an independent [StatefulData] state, while sharing:
/// - Partitioned in-memory caching via [CacheStore].
/// - Request coalescing and concurrency control via [TrooperQueryQueue].
/// - Diagnostic telemetry via [TelemetryHub].
///
/// Use `operator []` to acquire a bound [Accessor] for a specific entity key.
///
/// ### Example:
/// ```dart
/// final lectureQuery = KeyedQueryTrooper<String, Lecture, ()>(
///   namespace: 'lecture',
///   fetch: (id, _) => fetchLecture(id),
/// );
///
/// // Access single lecture via subscript operator:
/// final lecture101 = lectureQuery['math-101'];
/// final data = await lecture101.get();
///
/// // Watch all lectures collectively:
/// lectureQuery.watchAll().listen((map) {
///   print('Loaded ${map.length} lectures');
/// });
/// ```
final class KeyedQueryTrooper<K extends Object, T, P extends Parameter>
    extends KeyedTrooper<K, T, P> {
  /// Creates a [KeyedQueryTrooper] with a standard fetch function.
  factory KeyedQueryTrooper({
    required String namespace,
    required Future<T> Function(K key, P param) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool releaseUnwatchedKeys = false,
  }) => KeyedQueryTrooper.cancellable(
    namespace: namespace,
    fetch: (key, param, _) => fetch(key, param),
    persist: persist,
    config: config,
    sideEffects: sideEffects,
    cache: cache,
    queryQueue: queryQueue,
    telemetry: telemetry,
    releaseUnwatchedKeys: releaseUnwatchedKeys,
  );

  /// Creates a [KeyedQueryTrooper] with cooperative cancellation support via [TrooperCancelToken].
  KeyedQueryTrooper.cancellable({
    required super.namespace,
    required this.fetch,
    Persistence<T> this.persist = Persistence.none,
    super.config,
    super.sideEffects,
    super.cache,
    super.queryQueue,
    super.telemetry,
    super.releaseUnwatchedKeys,
  });

  /// The underlying fetch function executed to retrieve data for a key.
  final Future<T> Function(K key, P param, TrooperCancelToken token) fetch;

  @internal
  @override
  final PersistenceOf<Function> persist;

  /// The codec of [persist], or `null` if the data is not persisted.
  @internal
  late final TrooperCodec<T>? codec = persist.codecFor<T>();

  late final QueryEngine<T> _engine = QueryEngine<T>(
    config: config,
    cache: cache,
    queue: queryQueue,
    telemetry: telemetry,
    stored: StoredValues<T>(this, codec),
  );

  /// Subscript operator to acquire a bound [Accessor] targeting [key].
  @override
  Accessor<T, P> operator [](K key) => _KeyedBoundAccessor<K, T, P>(this, key);

  /// Reads the value for [key], returning cached data if fresh or fetching from source.
  Future<T> getKey(K key, P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('getKey');
    final parameterChanged = isParamChanged(key, parameter);
    recordParam(key, parameter);
    return _engine.get(
      _KeyedQueryRequest(this, key, parameter),
      forceRefresh: forceRefresh,
      parameterChanged: parameterChanged,
    );
  }

  /// Forces a fresh get of [key], bypassing cache freshness.
  Future<T> refreshKey(K key, P parameter) =>
      getKey(key, parameter, forceRefresh: true);

  /// Triggers a fetch of [key] in the background without awaiting the result.
  void triggerKey(K key, P parameter, {bool forceRefresh = false}) {
    ensureNotDisposed('triggerKey');
    getKey(key, parameter, forceRefresh: forceRefresh).ignore();
  }

  @override
  Future<Map<K, T>> getAll(
    Iterable<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) async {
    final keyList = keys.toList();
    final results = await Future.wait(
      keyList.map((key) => getKey(key, parameter, forceRefresh: forceRefresh)),
    );
    return Map<K, T>.fromIterables(keyList, results);
  }

  @override
  Future<Map<K, T>> refreshKeys(Iterable<K> keys, P parameter) =>
      getAll(keys, parameter, forceRefresh: true);

  @override
  void triggerKeys(Iterable<K> keys, P parameter, {bool forceRefresh = false}) {
    for (final key in keys) {
      triggerKey(key, parameter, forceRefresh: forceRefresh);
    }
  }

  /// Reads multiple keys concurrently and returns a map of their states.
  Future<Map<K, StatefulData<T>>> getMany(
    List<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) async {
    final states = await Future.wait(
      keys.map((key) async {
        try {
          final data = await getKey(key, parameter, forceRefresh: forceRefresh);
          // With releaseUnwatchedKeys the state may be gone already.
          final state = stream.stateOf(key);
          return state.isLoaded ? state : DataLoaded<T>(data);
        } catch (error, stackTrace) {
          final state = stream.stateOf(key);
          return state.isError
              ? state
              : DataError<T>(error, stackTrace: stackTrace);
        }
      }),
    );
    return Map.unmodifiable(
      Map<K, StatefulData<T>>.fromIterables(keys, states),
    );
  }

  /// Watches state updates for a single [key].
  StatefulStream<T> watchKey(K key, {P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watchKey');
    if (eager && initialParameter != null) {
      if (isParamChanged(key, initialParameter) ||
          needsLoad(
            currentKey(key),
            isWatched: stream.hasKeyListeners(key),
            config: config,
            isStale: () => cache.isStale(buildQueryKey(key, initialParameter)),
          )) {
        getKey(key, initialParameter).ignore();
      }
    }
    return stream.streamOf(key);
  }

  /// Manually sets data for [key] in cache and stream, returning the set [data].
  T setKey(K key, T data, P parameter) {
    ensureNotDisposed('setKey');
    recordParam(key, parameter);
    _engine.set(_KeyedQueryRequest(this, key, parameter), data);
    return data;
  }

  bool get _keepsStaleData =>
      config.stalePolicy == StalePolicy.keepStaleWhileRevalidate;

  /// Drops the cached and persisted data of [key] and cancels its requests in
  /// flight.
  ///
  /// While someone listens to [key], it loads again with its last parameter.
  /// The old data stays visible as [DataRefreshing] until then, unless the
  /// [TrooperConfig.stalePolicy] discards stale data.
  @override
  void invalidateKey(K key) => invalidateKeys([key]);

  @override
  void invalidateKeys(Iterable<K> keys) {
    if (isDisposed) return;
    final all = keys.toSet();
    final watched = _watchedParameters(all);
    purgeKeys(all, keepStateOf: _keepsStaleData ? {...watched.keys} : const {});
    _reload(watched);
  }

  /// Drops the cached and persisted data of all keys and cancels requests in
  /// flight.
  ///
  /// Keys that someone listens to load again, see [invalidateKey].
  @override
  void invalidate() {
    if (isDisposed) return;
    final watched = _watchedParameters(lastParams.keys);
    purge(keepStateOf: _keepsStaleData ? {...watched.keys} : const {});
    _reload(watched);
  }

  final Map<K, P> _reloads = {};

  /// Loads [parameters] again, once for all invalidations of the same moment.
  void _reload(Map<K, P> parameters) {
    for (final MapEntry(:key, value: parameter) in parameters.entries) {
      _engine.showReloading(_KeyedQueryRequest(this, key, parameter));
    }
    if (_reloads.isEmpty && parameters.isNotEmpty) {
      scheduleMicrotask(() {
        final reloads = Map<K, P>.of(_reloads);
        _reloads.clear();
        if (isDisposed) return;
        reloads.forEach((key, parameter) {
          // Someone may have asked for other data meanwhile.
          if (parameter != (lastParamOf(key) ?? parameter)) return;
          recordParam(key, parameter);
          _engine
              .get(
                _KeyedQueryRequest(this, key, parameter),
                forceRefresh: false,
                parameterChanged: false,
                readsStorage: false,
              )
              .ignore();
        });
      });
    }
    _reloads.addAll(parameters);
  }

  /// The last parameters of those [keys] that someone listens to.
  Map<K, P> _watchedParameters(Iterable<K> keys) => {
    for (final key in keys)
      if (stream.hasKeyListeners(key)) key: ?lastParamOf(key),
  };

  @internal
  @override
  void purgeKeys(Set<K> keys, {Set<Object> keepStateOf = const {}}) {
    _engine.abandon((k) => keys.contains(k.key));
    super.purgeKeys(keys, keepStateOf: keepStateOf);
  }

  @internal
  @override
  void purge({Set<Object> keepStateOf = const {}}) {
    _engine.abandon();
    super.purge(keepStateOf: keepStateOf);
  }

  @override
  Future<void> removeKeys(Iterable<K> keys) {
    final all = keys.toSet();
    all.forEach(_reloads.remove);
    _engine.abandon((k) => all.contains(k.key));
    return super.removeKeys(all);
  }

  @override
  Future<void> clear() {
    _reloads.clear();
    _engine.abandon();
    return super.clear();
  }

  @override
  Future<void> dispose() {
    _engine.dispose();
    return super.dispose();
  }

  /// Resumes the cache and loads outdated keys again if someone watches them,
  /// see [TrooperConfig.refetchOnResume].
  @override
  FutureOr<void> resume() {
    super.resume();
    if (config.refetchOnResume) _loadOutdated();
  }

  /// Loads failed keys again, and watched keys whose data is outdated, see
  /// [TrooperConfig.refetchOnReconnect].
  @override
  FutureOr<void> recover() {
    if (isDisposed) return null;
    for (final key in stream.activeKeys) {
      final parameter = lastParamOf(key);
      if (parameter != null && stream.stateOf(key).isError) {
        refreshKey(key, parameter).ignore();
      }
    }
    if (config.refetchOnReconnect) _loadOutdated();
  }

  @internal
  @override
  Duration? get refetchLead => config.refetchBeforeExpiry;

  @internal
  @override
  void refetchExpiring(K key) {
    final parameter = lastParamOf(key);
    if (parameter != null) {
      _engine.refetchVisible(_KeyedQueryRequest(this, key, parameter));
    }
  }

  @internal
  @override
  void hideExpired(K key) {
    final parameter = lastParamOf(key);
    if (parameter != null) {
      _engine.hideStale(_KeyedQueryRequest(this, key, parameter));
    }
  }

  void _loadOutdated() {
    if (isDisposed) return;
    _watchedParameters(lastParams.keys).forEach((key, parameter) {
      if (isOutdated(stream.stateOf(key))) getKey(key, parameter).ignore();
    });
  }

  /// Purges cache, cancels in-flight requests, and refreshes keys that have active listeners.
  @override
  FutureOr<void> didChangeDependencies() {
    if (isDisposed) return null;
    final watched = _watchedParameters(lastParams.keys);
    purge();
    if (!config.refreshAfterChangeDependencies) return null;
    watched.forEach((key, parameter) => refreshKey(key, parameter).ignore());
  }
}

/// One read of a [KeyedQueryTrooper] with a fixed key and parameter.
final class _KeyedQueryRequest<K extends Object, T, P extends Parameter>
    implements QueryRequest<T> {
  _KeyedQueryRequest(this._trooper, this._entityKey, this._parameter);

  final KeyedQueryTrooper<K, T, P> _trooper;
  final K _entityKey;
  final P _parameter;

  @override
  late final QueryKey key = _trooper.buildQueryKey(_entityKey, _parameter);

  @override
  bool get isActive => !_trooper.isParamChanged(_entityKey, _parameter);

  @override
  StatefulData<T> get state => _trooper.stream.stateOf(_entityKey);

  @override
  set state(StatefulData<T> value) => _trooper.stream.emit(_entityKey, value);

  @override
  Future<T> fetch(TrooperCancelToken token) =>
      _trooper.fetch(_entityKey, _parameter, token);

  @override
  FutureOr<T> transform(T data) {
    final transform = _trooper.sideEffects?.transformRequestResult;
    return transform == null ? data : transform(_entityKey, data, _parameter);
  }

  @override
  void onStarted() => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onRequestStarted?.call(_entityKey, _parameter),
  );

  @override
  void onData(T data) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onData?.call(_entityKey, data, _parameter),
  );

  @override
  void onError(Object error, StackTrace stackTrace) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onError?.call(
      _entityKey,
      error,
      stackTrace,
      _parameter,
    ),
  );

  @override
  void onFetchEnded() => _trooper.releaseIfUnused(_entityKey);
}

class _KeyedBoundAccessor<K extends Object, T, P extends Parameter>
    implements Accessor<T, P>, PageSource<T, P> {
  const _KeyedBoundAccessor(this._parent, this._key);
  final KeyedQueryTrooper<K, T, P> _parent;
  final K _key;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _KeyedBoundAccessor<K, T, P> &&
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
  Future<T> refresh(P parameter) => _parent.refreshKey(_key, parameter);

  @override
  void trigger(P parameter, {bool forceRefresh = false}) =>
      _parent.triggerKey(_key, parameter, forceRefresh: forceRefresh);

  @override
  StatefulData<T> current() => _parent.currentKey(_key);

  @override
  T? currentData() => _parent.currentKeyData(_key);

  @override
  void invalidate() => _parent.invalidateKey(_key);

  @override
  bool get keepsStaleData => _parent._keepsStaleData;

  @override
  Future<CacheEntry<T>?>? readKnown(P parameter) =>
      _parent._engine.readKnown(_parent.buildQueryKey(_key, parameter));
}
