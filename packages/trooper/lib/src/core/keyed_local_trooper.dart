import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/effects/trooper_keyed_side_effects.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';
import 'package:trooper/types/parameter.dart';

/// A [KeyedTrooper] managing in-memory mutable local application or UI state per key.
///
/// Designed for keyed collections of client-side state, drafts, input forms, or dynamic filters.
/// Provides:
/// - In-memory state tracking per entity [K].
/// - Optional asynchronous persistence and hydration via [persist].
/// - Fine-grained reactive streams per key as well as aggregate collection watching.
///
/// ### Example:
/// ```dart
/// final drafts = KeyedLocalTrooper<String, String, ()>(
///   namespace: 'chat_drafts',
///   initialValue: '',
///   persist: storage.string,
/// );
///
/// // Access single chat draft via subscript operator:
/// final chatDraft = drafts['room-101'];
/// print(chatDraft.currentData(())); // ''
///
/// // Mutate:
/// drafts.setKey('room-101', 'Hello world', ());
/// drafts.updateKey('room-101', (text) => '$text!', ());
/// drafts.resetKey('room-101', ());
///
/// // Watch all drafts:
/// drafts.watchAll().listen((map) {
///   print('Active drafts: ${map.length}');
/// });
/// ```
final class KeyedLocalTrooper<K extends Object, T, P extends Parameter>
    extends KeyedTrooper<K, T, P> {
  /// Creates a [KeyedLocalTrooper] with a static [initialValue] for all keys.
  KeyedLocalTrooper({
    required String namespace,
    required T initialValue,
    TrooperConfig? config,
    CacheStore? cache,
    KeyedTrooperSideEffects<K, T, P>? sideEffects,
    Persistence<T> persist = Persistence.none,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) : this.builder(
         namespace: namespace,
         initialValueFactory: (_) => initialValue,
         config: config,
         cache: cache,
         sideEffects: sideEffects,
         persist: persist,
         queryQueue: queryQueue,
         telemetry: telemetry,
       );

  /// Creates a [KeyedLocalTrooper] using a dynamic [initialValueFactory] per key.
  KeyedLocalTrooper.builder({
    required super.namespace,
    required this.initialValueFactory,
    super.config,
    super.cache,
    super.sideEffects,
    Persistence<T> this.persist = Persistence.none,
    super.queryQueue,
    super.telemetry,
  }) {
    stream.initialStateOf = _initialStateOf;
  }

  /// Function generating baseline initial value for any given key.
  final T Function(K key) initialValueFactory;

  @internal
  @override
  final PersistenceOf<Function> persist;

  /// The codec of [persist], or `null` if the data is not persisted.
  @internal
  late final TrooperCodec<T>? codec = persist.codecFor<T>();

  late final StoredValues<T> _stored = StoredValues<T>(
    this,
    codec,
    keepUnreadable: true,
  );

  /// The value of every key and parameter that was set or read from storage.
  /// Invalidating a key drops its map, so that a read still running notices it.
  final Map<K, Map<P, T>> _values = {};

  /// Whether hydration of [key] from L2 storage is over for its last used
  /// parameter, because a read finished or because [setKey] replaced its state
  /// first.
  bool isHydratedKey(K key) =>
      _values[key]?.containsKey(lastParamOf(key)) ?? false;

  /// Returns the baseline initial value for [key].
  T initialValueOf(K key) => initialValueFactory(key);

  StatefulData<T> _initialStateOf(K key) => DataLoaded(
    initialValueFactory(key),
    metadata: DataMetadata.now(source: DataSource.local),
  );

  /// Convenient subscript operator to acquire a bound [Accessor] for [key].
  @override
  Accessor<T, P> operator [](K key) =>
      _KeyedLocalBoundAccessor<K, T, P>(this, key);

  /// Updates the local state for [key] to [value] and returns the updated value.
  ///
  /// Emits [DataLoaded] on [stream], updates L1 cache, and asynchronously persists
  /// to L2 storage if configured.
  ///
  /// [value] wins over persisted state: it ends hydration of [key], so a storage
  /// read that is still running is discarded and no new one starts. To build
  /// [value] from persisted state, await [getKey] first; otherwise the persisted
  /// state is replaced without having been seen.
  T setKey(K key, T value, P parameter) {
    final qKey = _apply(key, value, parameter);
    final entry = encodeLocalState(qKey, codec, value);
    if (entry != null) writeStored(storageFor(qKey)!, qKey, entry);
    return value;
  }

  /// Sets [value] for [key] in memory and awaits asynchronous persistence to [StorageBackend],
  /// throwing a [TrooperStorageException] if writing to persistent storage fails
  /// or is not possible for [key] (see [QueryKey.hasStableStorageKey]), or a
  /// [TrooperCodecException] if the codec cannot encode [value].
  Future<T> setKeyAsync(K key, T value, P parameter) async {
    final qKey = _apply(key, value, parameter);
    ensureStorable(qKey);
    final entry = encodeLocalState(qKey, codec, value);
    if (entry != null) await writeStoredAsync(storageFor(qKey)!, qKey, entry);
    return value;
  }

  /// Replaces the in-memory state of [key] and returns the key it is stored
  /// under.
  QueryKey _apply(K key, T value, P parameter) {
    ensureNotDisposed('setKey');
    (_values[key] ??= {})[parameter] = value;
    recordParam(key, parameter);
    final qKey = buildQueryKey(key, parameter);

    cache.put(
      qKey,
      value,
      timeToLive: config.timeToLive,
      source: DataSource.local,
    );

    final entry = cache.getEntry<T>(qKey);
    stream.emitData(key, value, metadata: entry?.metadata);

    if (telemetry.hasListeners) {
      telemetry.emit(DataSetEvent(qKey, source: DataSource.local));
    }

    runSideEffect(() => sideEffects?.onData?.call(key, value, parameter));
    return qKey;
  }

  /// The value of [key] and [parameter], or the initial value of [key] if it has
  /// none yet.
  T _valueOf(K key, P parameter) => switch (_values[key]) {
    final values? when values.containsKey(parameter) => values[parameter] as T,
    _ => initialValueFactory(key),
  };

  /// Updates the state for [key] by applying [transform] to its current value
  /// for [parameter] and returns the updated value.
  ///
  /// Before hydration the current value is not yet the persisted one, and the
  /// result replaces it as described on [setKey]. Await [getKey] first to
  /// transform persisted state.
  T updateKey(K key, T Function(T current) transform, P parameter) =>
      setKey(key, transform(_valueOf(key, parameter)), parameter);

  /// Resets the state for [key] back to its initial value, deletes persistent storage,
  /// and returns the initial value.
  T resetKey(K key, P parameter) {
    ensureNotDisposed('resetKey');
    final initial = initialValueFactory(key);
    final qKey = _apply(key, initial, parameter);
    final storage = storageFor(qKey);
    if (storage != null) deleteStored(storage, qKey);
    return initial;
  }

  /// Resets state for [key] back to its initial value and awaits deletion from persistent storage,
  /// throwing a [TrooperStorageException] if storage deletion fails.
  Future<T> resetKeyAsync(K key, P parameter) async {
    ensureNotDisposed('resetKey');
    final initial = initialValueFactory(key);
    final qKey = _apply(key, initial, parameter);
    final storage = storageFor(qKey);
    if (storage != null) await deleteStoredAsync(storage, qKey);
    return initial;
  }

  /// Resets all currently tracked keys back to their initial values.
  void resetAll() {
    ensureNotDisposed('resetAll');
    for (final key in activeKeys) {
      final param = lastParamOf(key);
      if (param != null) {
        resetKey(key, param);
      }
    }
  }

  /// Sets multiple key-value pairs in memory and fires asynchronous persistence for each.
  Map<K, T> setAll(Map<K, T> entries, P parameter) {
    entries.forEach((key, value) {
      setKey(key, value, parameter);
    });
    return entries;
  }

  /// Sets multiple key-value pairs in memory and awaits asynchronous persistence for all of them.
  ///
  /// Throws a [TrooperStorageException] if writing to persistent storage fails for any entry.
  Future<Map<K, T>> setAllAsync(Map<K, T> entries, P parameter) async {
    await Future.wait(
      entries.entries.map((e) => setKeyAsync(e.key, e.value, parameter)),
    );
    return entries;
  }

  /// Updates multiple keys using their corresponding [transforms] functions.
  Map<K, T> updateAll(Map<K, T Function(T current)> transforms, P parameter) {
    final results = <K, T>{};
    transforms.forEach((key, transform) {
      results[key] = updateKey(key, transform, parameter);
    });
    return results;
  }

  /// Resets the specified [keys] back to their initial values, deletes persistent storage,
  /// and returns a map of their initial values.
  Map<K, T> resetKeys(Iterable<K> keys, P parameter) {
    final results = <K, T>{};
    for (final key in keys) {
      results[key] = resetKey(key, parameter);
    }
    return results;
  }

  /// Resets the specified [keys] back to their initial values and awaits deletion from persistent storage.
  ///
  /// Throws a [TrooperStorageException] if storage deletion fails.
  Future<Map<K, T>> resetKeysAsync(Iterable<K> keys, P parameter) async {
    final keyList = keys.toList();
    final results = await Future.wait(
      keyList.map((k) => resetKeyAsync(k, parameter)),
    );
    return Map<K, T>.fromIterables(keyList, results);
  }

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

  /// Reads the value for [key], returning cached data if fresh, hydrating from L2
  /// storage if configured, or falling back to [initialValueFactory].
  ///
  /// Every parameter has its own value. The stream of [key] shows that of the
  /// last used one.
  Future<T> getKey(K key, P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('getKey');
    final isOtherParameter = isParamChanged(key, parameter);
    recordParam(key, parameter);
    final qKey = buildQueryKey(key, parameter);

    // Until the key is hydrated, L1 can hold the initial value [watchKey]
    // showed, which must not hide the persisted one.
    final awaitsHydration = !isHydratedKey(key) && _stored.isEnabledFor(qKey);

    // 1. Check L1 Memory Cache (local state is always kept in memory)
    if (!forceRefresh && !awaitsHydration) {
      final entry = cache.getEntry<T>(qKey);
      if (entry != null && entry.isFresh) {
        if (telemetry.hasListeners) {
          telemetry.emit(
            CacheHitEvent(qKey, isFresh: true, metadata: entry.metadata),
          );
        }
        stream.emitData(key, entry.data, metadata: entry.metadata);
        return entry.data;
      }
    }

    if (isOtherParameter) {
      stream.emitData(
        key,
        _valueOf(key, parameter),
        metadata: DataMetadata.now(source: DataSource.local),
      );
    }

    // 2. Hydrate from L2 Storage if configured and not yet hydrated
    if (awaitsHydration) {
      final values = _values[key] ??= {};
      // Whatever this read would apply or delete is out of date once the value
      // has moved on while it ran.
      bool isCurrent() =>
          identical(values, _values[key]) &&
          !values.containsKey(parameter) &&
          !isDisposed;

      final stored = await _stored.restore(
        qKey,
        isCurrent: isCurrent,
        allowExpired: true,
      );
      if (!isCurrent()) return _valueOf(key, parameter);
      values[parameter] = stored == null
          ? initialValueFactory(key)
          : stored.data;
      if (stored != null) {
        cache.putEntry(qKey, stored);
        if (telemetry.hasListeners) {
          telemetry.emit(
            CacheHitEvent(qKey, isFresh: true, metadata: stored.metadata),
          );
        }
        if (parameter == lastParamOf(key)) {
          stream.emitData(key, stored.data, metadata: stored.metadata);
        }
        runSideEffect(
          () => sideEffects?.onData?.call(key, stored.data, parameter),
        );
        return stored.data;
      }
    }

    // 3. Fallback to stream value or initial baseline
    if (!stream.containsKey(key)) {
      final initial = initialValueFactory(key);
      cache.put(
        qKey,
        initial,
        timeToLive: config.timeToLive,
        source: DataSource.local,
      );
      final entry = cache.getEntry<T>(qKey);
      stream.emitData(key, initial, metadata: entry?.metadata);
      return initial;
    }

    return _valueOf(key, parameter);
  }

  /// Refreshes the value for [key] by re-reading from storage.
  Future<T> refreshKey(K key, P parameter) =>
      getKey(key, parameter, forceRefresh: true);

  /// Triggers reading or hydrating data for [key] without awaiting the result.
  void triggerKey(K key, P parameter, {bool forceRefresh = false}) {
    ensureNotDisposed('triggerKey');
    getKey(key, parameter, forceRefresh: forceRefresh).ignore();
  }

  /// Watches state updates for a single [key].
  StatefulStream<T> watchKey(K key, {P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watchKey');
    if (!stream.containsKey(key)) {
      final initial = initialValueFactory(key);
      if (initialParameter != null) {
        recordParam(key, initialParameter);
        final qKey = buildQueryKey(key, initialParameter);
        cache.put(
          qKey,
          initial,
          timeToLive: config.timeToLive,
          source: DataSource.local,
        );
        final entry = cache.getEntry<T>(qKey);
        stream.emitData(key, initial, metadata: entry?.metadata);
      } else {
        stream.emitData(
          key,
          initial,
          metadata: DataMetadata.now(source: DataSource.local),
        );
      }
    }

    if (eager &&
        initialParameter != null &&
        (isParamChanged(key, initialParameter) ||
            codec != null && !isHydratedKey(key))) {
      getKey(key, initialParameter).ignore();
    }

    return stream.streamOf(key);
  }

  /// Deletes the persisted values of [keys], which return to their initial
  /// value.
  @override
  void invalidateKeys(Iterable<K> keys) {
    if (isDisposed) return;
    final all = keys.toSet();
    super.invalidateKeys(all);
    all.forEach(_values.remove);
    _forgetUnwatched(all);
  }

  /// Deletes all persisted values; every key returns to its initial value.
  @override
  void invalidate() {
    if (isDisposed) return;
    super.invalidate();
    _values.clear();
    _forgetUnwatched(activeKeys);
  }

  /// Removes [keys] that nobody listens to, so that [currentDataMap] only
  /// holds values that were set or are on screen.
  void _forgetUnwatched(Set<K> keys) => stream.removeKeys([
    for (final key in keys)
      if (!stream.hasKeyListeners(key)) key,
  ]).ignore();

  @override
  Future<void> removeKeys(Iterable<K> keys) async {
    if (isDisposed) return;
    final all = keys.toSet();
    all.forEach(_values.remove);
    await super.removeKeys(all);
  }

  @override
  Future<void> clearAll() async {
    if (isDisposed) return;
    _values.clear();
    await super.clearAll();
  }

  /// Does nothing: local state has no source that could give another answer,
  /// and a token refresh must not wipe what the user entered.
  @override
  FutureOr<void> didChangeDependencies() {}

  @override
  Future<void> dispose() async {
    _values.clear();
    await super.dispose();
  }
}

class _KeyedLocalBoundAccessor<K extends Object, T, P extends Parameter>
    implements Accessor<T, P> {
  const _KeyedLocalBoundAccessor(this._parent, this._key);
  final KeyedLocalTrooper<K, T, P> _parent;
  final K _key;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _KeyedLocalBoundAccessor<K, T, P> &&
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
