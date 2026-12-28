import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/expiry_timer.dart';
import 'package:trooper/src/core/keyed_accessor.dart';
import 'package:trooper/src/core/keyed_trooper_accessor.dart';
import 'package:trooper/src/effects/trooper_keyed_side_effects.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/clearable.dart';
import 'package:trooper/src/storage/invalidatable.dart';
import 'package:trooper/src/storage/storage_access.dart';
import 'package:trooper/src/stream/keyed_stateful_stream.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';
import 'package:trooper/types/parameter.dart';

/// Abstract base class for all keyed resource collections in Trooper.
///
/// Implements [KeyedAccessor] and [LifecycleAware], managing:
/// - Keyed reactive state broadcasting through [stream].
/// - In-memory L1 cache through [cache].
/// - Concurrency, deduplication, and cancellation through [queryQueue].
/// - Diagnostic telemetry through [telemetry].
/// - Configuration parameters through [config].
/// - Per-key parameter tracking through [lastParams].
abstract base class KeyedTrooper<K extends Object, T, P extends Parameter>
    with LifecycleAware, StorageAccess
    implements Invalidatable, Clearable {
  /// Creates a [KeyedTrooper] with the specified [namespace] and dependencies.
  @internal
  KeyedTrooper({
    required this.namespace,
    this.sideEffects,
    TrooperConfig? config,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    this.releaseUnwatchedKeys = false,
  }) : config = TrooperConfig.resolve(config),
       _ownsCache = (cache == null),
       _ownsQueryQueue = (queryQueue == null),
       cache = cache ?? CacheStore(),
       queryQueue = queryQueue ?? TrooperQueryQueue(),
       telemetry = telemetry ?? TelemetryHub.global,
       stream = KeyedStatefulStream<K, T>() {
    joinStorage(sharedCache: cache);
    if (releaseUnwatchedKeys) stream.onKeyUnwatched = releaseIfUnused;
    if (canExpire && (refetchLead != null || sideEffects?.onExpired != null)) {
      stream.activityOf = _followExpiry;
    }
  }

  /// Creates the timer of [key], which lives as long as the state of the key.
  void Function() _followExpiry(K key) {
    final timer = _expiryTimers[key] = ExpiryTimer(_KeyExpiry(this, key));
    return () {
      final isCurrent = identical(_expiryTimers[key], timer);
      if (isCurrent && stream.containsKey(key)) return timer.update();
      timer.stop();
      if (isCurrent) _expiryTimers.remove(key);
    };
  }

  /// The timers of all keys that have a state.
  final Map<K, ExpiryTimer<T>> _expiryTimers = {};
  bool _isPaused = false;

  /// Whether the data has a time to live at all.
  @internal
  bool get canExpire => true;

  /// How long before the end of its time to live watched data loads again.
  @internal
  Duration? get refetchLead => null;

  /// Loads the visible data of [key] again that is about to expire.
  @internal
  void refetchExpiring(K key) {}

  /// Hides the visible data of [key] that has expired, if it is not wanted.
  @internal
  void hideExpired(K key) {}

  final bool _ownsCache;
  final bool _ownsQueryQueue;

  /// Logical name of this query or resource collection family.
  @override
  final String namespace;

  /// Configuration defining TTL, stale policy, conflicts, retries and timeout.
  @override
  final TrooperConfig config;

  /// Optional side-effect callbacks for lifecycle hooks.
  final KeyedTrooperSideEffects<K, T, P>? sideEffects;

  /// In-memory L1 cache store.
  final CacheStore cache;

  /// Concurrency and request queue.
  final TrooperQueryQueue queryQueue;

  /// Telemetry hub for diagnostic events.
  @override
  final TelemetryHub telemetry;

  /// Keyed stateful stream emitting [StatefulData] transitions per key.
  @internal
  final KeyedStatefulStream<K, T> stream;

  /// Whether the in-memory state of a key is dropped once nobody watches it.
  ///
  /// By default (`false`) a keyed trooper keeps the latest state, the last
  /// parameter and similar per-key data of every key it has seen until
  /// [removeKey], [clear] or [dispose], so memory grows with the key space.
  ///
  /// With `true`, a key is released when it has no listener on its stream (and
  /// nobody listens to `stream.watchAll()` or `stream.watchKeys()`), no request
  /// for it is in flight and, for stream troopers, no upstream connection is
  /// open. Releasing keeps the L1 cache and L2 storage, so the next `getKey` or
  /// eager `watchKey` serves cached data instantly; bound the cache with
  /// `CacheStore(maxEntries: …)`. After release, [currentKeyData] returns
  /// `null`, and a per-key stream object obtained earlier is closed: call
  /// `watchKey` again instead of re-listening to an old stream.
  final bool releaseUnwatchedKeys;

  /// Internal tracking map of the most recently used parameters for each key.
  @internal
  final Map<K, P> lastParams = {};
  bool _isDisposed = false;

  /// Whether this keyed trooper collection has been disposed.
  bool get isDisposed => _isDisposed;

  /// Throws a [StateError] naming [operation] if this trooper has been
  /// disposed (see [LifecycleAware.dispose]).
  @internal
  void ensureNotDisposed(String operation) {
    if (_isDisposed) {
      throw StateError(
        'Cannot call $operation() on disposed $runtimeType "$namespace".',
      );
    }
  }

  /// The parameter used for the most recent operation on [key], or `null` if none has been recorded yet.
  P? lastParamOf(K key) => lastParams[key];

  /// Records the last executed parameter for [key].
  @internal
  void recordParam(K key, P parameter) {
    lastParams[key] = parameter;
  }

  /// Builds the unique [QueryKey] for [key] and [parameter] and records the parameter.
  @internal
  QueryKey buildQueryKey(K key, P parameter) =>
      QueryKey.keyed(namespace, key: key, parameter: parameter);

  /// Checks whether [parameter] differs from the last parameter used for [key].
  @internal
  bool isParamChanged(K key, P parameter) {
    final last = lastParams[key];
    if (last == null) return false;
    return parameter != last;
  }

  /// Executes a side-effect callback without letting its failure break the
  /// request.
  ///
  /// A synchronous or asynchronous failure is reported to the current [Zone]
  /// as an uncaught error (like a failing stream listener), so it reaches
  /// `runZonedGuarded`, `PlatformDispatcher.onError` or a crash reporter.
  @internal
  void runSideEffect(FutureOr<void> Function()? callback) {
    if (callback == null) return;
    try {
      final result = callback();
      if (result is Future) {
        unawaited(result);
      }
    } catch (error, stackTrace) {
      Zone.current.handleUncaughtError(error, stackTrace);
    }
  }

  // --- KeyedAccessor Facade ---

  /// Read-only [KeyedAccessor] facade over this keyed trooper.
  late final KeyedAccessor<K, T, P> accessor = KeyedTrooperAccessor<K, T, P>(
    accessorFactory: (k) => this[k],
    stream: stream,
    onInvalidate: invalidate,
    onInvalidateKey: invalidateKey,
    onRefresh: () async {
      await Future.wait([
        for (final MapEntry(:key, value: parameter) in lastParams.entries)
          this[key].refresh(parameter),
      ]);
      return currentDataMap;
    },
  );

  Accessor<T, P> operator [](K key);

  Map<K, StatefulData<T>> get currentStates => stream.currentStates;

  Map<K, T> get currentDataMap => stream.currentDataMap;

  Set<K> get activeKeys => stream.activeKeys;

  int get count => stream.count;

  Stream<Map<K, StatefulData<T>>> watchAll() {
    ensureNotDisposed('watchAll');
    return stream.watchAll();
  }

  Stream<Set<K>> watchKeys() {
    ensureNotDisposed('watchKeys');
    return stream.watchKeys();
  }

  // --- Collection-level Accessor<Map<K, T>, ()> delegation ---

  StatefulStream<Map<K, T>> watch({()? initialParameter, bool eager = false}) {
    ensureNotDisposed('watch');
    return accessor.watch(initialParameter: initialParameter, eager: eager);
  }

  Future<Map<K, T>> get(() parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('get');
    return accessor.get(parameter, forceRefresh: forceRefresh);
  }

  Future<Map<K, T>> refresh(() parameter) async {
    ensureNotDisposed('refresh');
    return accessor.refresh(parameter);
  }

  void trigger(() parameter, {bool forceRefresh = false}) {
    ensureNotDisposed('trigger');
    accessor.trigger(parameter, forceRefresh: forceRefresh);
  }

  StatefulData<Map<K, T>> current() => accessor.current();

  Map<K, T>? currentData() => accessor.currentData();

  // --- Single Key State Queries ---

  /// Returns the current state for [key] synchronously.
  StatefulData<T> currentKey(K key) => stream.stateOf(key);

  /// Returns the unwrapped data payload for [key] synchronously, or `null`.
  T? currentKeyData(K key) => stream.dataOf(key);

  // --- Invalidation & Cleanup ---

  /// Invalidates the cache entry, clears persistent storage, and resets state to [DataInitial] for [key].
  ///
  /// Removes the persisted entries of [key] for every parameter, including
  /// those written in earlier sessions. Requests for [key] still in flight
  /// are cancelled with a [TrooperCancelledException].
  void invalidateKey(K key) => invalidateKeys([key]);

  /// Invalidates multiple [keys] like [invalidateKey], in one pass.
  void invalidateKeys(Iterable<K> keys) {
    if (!isDisposed) purgeKeys(keys.toSet());
  }

  /// Drops the cached and persisted data of [keys] without loading it again.
  ///
  /// The visible state of [keepStateOf] stays until a reload replaces it.
  @internal
  void purgeKeys(Set<K> keys, {Set<Object> keepStateOf = const {}}) {
    for (final key in keys) {
      final parameter = lastParamOf(key);
      if (parameter != null && telemetry.hasListeners) {
        telemetry.emit(
          CacheInvalidatedEvent(
            QueryKey.keyed(namespace, key: key, parameter: parameter),
          ),
        );
      }
    }
    _dropStored(keys, reason: 'Key was invalidated');
    for (final key in keys) {
      if (keepStateOf.contains(key)) {
        stream.notifyInvalidated(key);
      } else {
        lastParams.remove(key);
        stream.resetKey(key);
      }
    }
  }

  /// Cancels the requests of [keys] and removes them from cache and storage,
  /// for every parameter and including entries of earlier sessions.
  ///
  /// Completes when the persisted entries are deleted.
  Future<void> _dropStored(Set<K> keys, {required String reason}) {
    for (final key in keys) {
      queryQueue.cancelSlot(namespace, key, reason: reason);
    }
    cache.removeWhere((k) => k.matchesName(namespace) && keys.contains(k.key));
    final entities = {for (final key in keys) QueryKey.encodeEntity(key)};
    return purgeStorage(
      where: (storageKey) => entities.contains(
        QueryKey.storageEntity(storageKey, namespace: namespace),
      ),
    );
  }

  /// Invalidates all keys belonging to this query family. Implements [Invalidatable].
  ///
  /// Removes every persisted entry of the namespace, including entries
  /// written in earlier sessions. Requests still in flight are cancelled
  /// with a [TrooperCancelledException].
  @override
  void invalidate() {
    if (!isDisposed) purge();
  }

  /// Drops all cached and persisted data without loading it again.
  ///
  /// The visible state of [keepStateOf] stays until a reload replaces it.
  @internal
  void purge({Set<Object> keepStateOf = const {}}) {
    queryQueue.cancelNamespace(namespace);
    for (final key in stream.activeKeys) {
      if (keepStateOf.contains(key)) {
        stream.notifyInvalidated(key);
      } else {
        stream.resetKey(key);
      }
    }
    lastParams.removeWhere((key, _) => !keepStateOf.contains(key));
    cache.removeName(namespace);
    purgeStorage();
    if (telemetry.hasListeners) {
      telemetry.emit(CacheInvalidatedEvent(QueryKey(namespace, const ())));
    }
  }

  Future<Map<K, T>> getAll(
    Iterable<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) => accessor.getAll(keys, parameter, forceRefresh: forceRefresh);

  Future<Map<K, T>> refreshKeys(Iterable<K> keys, P parameter) =>
      accessor.refreshKeys(keys, parameter);

  void triggerKeys(
    Iterable<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) => accessor.triggerKeys(keys, parameter, forceRefresh: forceRefresh);

  /// Removes [key] from the stream, cache, and optional persistent storage.
  ///
  /// Persisted entries of [key] are removed for every parameter, including
  /// those written in earlier sessions. Completes when they are deleted.
  Future<void> removeKey(K key) => removeKeys([key]);

  /// Removes multiple [keys] like [removeKey], in one pass.
  Future<void> removeKeys(Iterable<K> keys) async {
    if (isDisposed) return;
    final toRemove = keys.toSet();
    final purged = _dropStored(toRemove, reason: 'Key was removed');
    toRemove.forEach(lastParams.remove);
    await stream.removeKeys(toRemove);
    await purged;
  }

  /// Drops the state of [key] soon if nothing needs it, see
  /// [releaseUnwatchedKeys].
  @internal
  void releaseIfUnused(K key) {
    if (!releaseUnwatchedKeys) return;
    // Deferred, so a listener that re-subscribes right away keeps the key.
    scheduleMicrotask(() {
      if (_isDisposed || stream.isClosed || !stream.containsKey(key)) return;
      if (stream.hasKeyListeners(key) || stream.hasAggregateListeners) return;
      if (stream.hasKeyObservers(key)) return;
      if (canReleaseKey(key)) releaseKeyState(key);
    });
  }

  /// Whether the in-memory state of [key] may be dropped now, see
  /// [releaseUnwatchedKeys]. Subclasses add their own conditions.
  @internal
  @mustCallSuper
  bool canReleaseKey(K key) => !queryQueue.hasOngoing(
    QueryKey.keyed(namespace, key: key, parameter: const ()),
  );

  /// Drops the in-memory state of [key] but keeps cache and storage.
  @internal
  @mustCallSuper
  void releaseKeyState(K key) {
    lastParams.remove(key);
    unawaited(stream.removeKey(key));
  }

  /// Pauses cache expiration timers while backgrounded.
  @override
  void pause() {
    if (isDisposed) return;
    _isPaused = true;
    for (final timer in _expiryTimers.values) {
      timer.update();
    }
    // Others may use a cache that was passed in.
    if (_ownsCache) cache.pause();
  }

  /// Resumes cache expiration timers upon foregrounding.
  @override
  FutureOr<void> resume() {
    if (isDisposed) return null;
    if (_ownsCache) cache.resume();
    _isPaused = false;
    for (final timer in _expiryTimers.values.toList()) {
      timer.catchUp();
    }
  }

  /// Deletes all keys with their cached and persisted data, including entries of
  /// earlier sessions, without loading them again.
  ///
  /// Completes when the persisted entries are deleted.
  @override
  Future<void> clear() async {
    if (isDisposed) return;
    queryQueue.cancelNamespace(namespace);
    lastParams.clear();
    cache.removeName(namespace);
    final purged = purgeStorage();
    await stream.clear();
    await purged;
  }

  @override
  @mustCallSuper
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    leaveStorage();
    lastParams.clear();
    await stream.dispose();
    if (_ownsQueryQueue) {
      await queryQueue.dispose();
    }
    if (_ownsCache) {
      await cache.dispose();
    }
  }
}

/// The visible data of one key at the end of its time to live.
final class _KeyExpiry<K extends Object, T, P extends Parameter>
    implements ExpiryTarget<T> {
  const _KeyExpiry(this._trooper, this._key);
  final KeyedTrooper<K, T, P> _trooper;
  final K _key;

  @override
  Duration? get refetchLead => _trooper.refetchLead;

  @override
  StatefulData<T> get state => _trooper.stream.stateOf(_key);

  @override
  bool get isWatched =>
      !_trooper._isPaused && _trooper.stream.hasKeyListeners(_key);

  @override
  void refetch() => _trooper.refetchExpiring(_key);

  @override
  void hideExpired() => _trooper.hideExpired(_key);

  @override
  void onExpired(T data) {
    final parameter = _trooper.lastParamOf(_key);
    if (parameter == null) return;
    _trooper.runSideEffect(
      () => _trooper.sideEffects?.onExpired?.call(_key, data, parameter),
    );
  }
}
