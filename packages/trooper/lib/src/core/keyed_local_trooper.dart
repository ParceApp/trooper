import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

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
/// final drafts = KeyedLocalTrooper<String, String>(
///   namespace: 'chat_drafts',
///   initialValue: '',
///   persist: storage.string,
/// );
///
/// // Access single chat draft via subscript operator:
/// final chatDraft = drafts['room-101'];
/// print(chatDraft.currentData()); // ''
///
/// // Mutate:
/// drafts.setKey('room-101', 'Hello world');
/// drafts.updateKey('room-101', (text) => '$text!');
/// drafts.resetKey('room-101');
///
/// // Watch all drafts:
/// drafts.watchAll().listen((map) {
///   print('Active drafts: ${map.length}');
/// });
/// ```
final class KeyedLocalTrooper<K extends Object, T>
    extends KeyedTrooper<K, T, ()> {
  /// Creates a [KeyedLocalTrooper] with a static [initialValue] for all keys.
  KeyedLocalTrooper({
    required super.namespace,
    required T initialValue,
    super.config,
    super.cache,
    super.sideEffects,
    Persistence<T> this.persist = Persistence.none,
    super.queryQueue,
    super.telemetry,
  }) : initialValueFactory = ((_) => initialValue) {
    stream.initialStateOf = _initialStateOf;
  }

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

  // Nothing loads local state again, so DataInitial would stay forever.
  StatefulData<T> _initialStateOf(K key) => DataLoaded(
    initialValueFactory(key),
    metadata: DataMetadata.now(source: DataSource.local),
  );

  // Local state is loaded from nowhere, so it has no parameter.
  static const _none = ();

  /// Function generating baseline initial value for any given key.
  final T Function(K key) initialValueFactory;

  /// Local state never expires.
  @internal
  @override
  bool get canExpire => false;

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

  /// How far each key is restored from storage. Removing a key drops its entry,
  /// so that a read still running notices it.
  final Map<K, _Hydration> _hydrations = {};

  /// Whether hydration of [key] from L2 storage is over, because a read finished
  /// or because [setKey] replaced its state first.
  bool isHydratedKey(K key) => _hydrations[key]?.isOver ?? false;

  // Local state is never loading and never fails. Unlike currentKeyData(), this
  // tells a value of null from no value.
  T _valueOf(K key) => (currentKey(key) as DataLoaded<T>).data;

  /// Returns the baseline initial value for [key].
  T initialValueOf(K key) => initialValueFactory(key);

  /// Convenient subscript operator to acquire a bound [Accessor] for [key].
  @override
  Accessor<T, ()> operator [](K key) =>
      _KeyedLocalBoundAccessor<K, T>(this, key);

  /// Updates the local state for [key] to [value] and returns the updated value.
  ///
  /// Emits [DataLoaded] on [stream], updates L1 cache, and asynchronously persists
  /// to L2 storage if configured.
  ///
  /// [value] wins over persisted state: it ends hydration of [key], so a storage
  /// read that is still running is discarded and no new one starts. To build
  /// [value] from persisted state, await [getKey] first; otherwise the persisted
  /// state is replaced without having been seen.
  T setKey(K key, T value) {
    final qKey = _apply(key, value);
    final entry = encodeLocalState(qKey, codec, value);
    if (entry != null) writeStored(storageFor(qKey)!, qKey, entry);
    return value;
  }

  /// Sets [value] for [key] in memory and awaits asynchronous persistence to [StorageBackend],
  /// throwing a [TrooperStorageException] if writing to persistent storage fails
  /// or is not possible for [key] (see [QueryKey.hasStableStorageKey]), or a
  /// [TrooperCodecException] if the codec cannot encode [value].
  Future<T> setKeyAsync(K key, T value) async {
    final qKey = _apply(key, value);
    ensureStorable(qKey);
    final entry = encodeLocalState(qKey, codec, value);
    if (entry != null) await writeStoredAsync(storageFor(qKey)!, qKey, entry);
    return value;
  }

  /// Replaces the in-memory state of [key] and returns the key it is stored
  /// under.
  QueryKey _apply(K key, T value) {
    ensureNotDisposed('setKey');
    (_hydrations[key] ??= _Hydration()).isOver = true;
    recordParam(key, _none);
    final qKey = buildQueryKey(key, _none);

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

    runSideEffect(() => sideEffects?.onData?.call(key, value, _none));
    return qKey;
  }

  /// Updates the state for [key] by applying [transform] to its current value
  /// and returns the updated value.
  ///
  /// Before hydration the current value is not yet the persisted one, and the
  /// result replaces it as described on [setKey]. Await [getKey] first to
  /// transform persisted state.
  T updateKey(K key, T Function(T current) transform) =>
      setKey(key, transform(_valueOf(key)));

  /// Resets the state for [key] back to its initial value, deletes persistent storage,
  /// and returns the initial value.
  T resetKey(K key) {
    ensureNotDisposed('resetKey');
    final initial = initialValueFactory(key);
    final qKey = _apply(key, initial);
    final storage = storageFor(qKey);
    if (storage != null) deleteStored(storage, qKey);
    return initial;
  }

  /// Resets state for [key] back to its initial value and awaits deletion from persistent storage,
  /// throwing a [TrooperStorageException] if storage deletion fails.
  Future<T> resetKeyAsync(K key) async {
    ensureNotDisposed('resetKey');
    final initial = initialValueFactory(key);
    final qKey = _apply(key, initial);
    final storage = storageFor(qKey);
    if (storage != null) await deleteStoredAsync(storage, qKey);
    return initial;
  }

  /// Resets all currently tracked keys back to their initial values.
  void resetAll() {
    ensureNotDisposed('resetAll');
    activeKeys.forEach(resetKey);
  }

  /// Sets multiple key-value pairs in memory and fires asynchronous persistence for each.
  Map<K, T> setAll(Map<K, T> entries) {
    entries.forEach((key, value) {
      setKey(key, value);
    });
    return entries;
  }

  /// Sets multiple key-value pairs in memory and awaits asynchronous persistence for all of them.
  ///
  /// Throws a [TrooperStorageException] if writing to persistent storage fails for any entry.
  Future<Map<K, T>> setAllAsync(Map<K, T> entries) async {
    await Future.wait(entries.entries.map((e) => setKeyAsync(e.key, e.value)));
    return entries;
  }

  /// Updates multiple keys using their corresponding [transforms] functions.
  Map<K, T> updateAll(Map<K, T Function(T current)> transforms) {
    final results = <K, T>{};
    transforms.forEach((key, transform) {
      results[key] = updateKey(key, transform);
    });
    return results;
  }

  /// Resets the specified [keys] back to their initial values, deletes persistent storage,
  /// and returns a map of their initial values.
  Map<K, T> resetKeys(Iterable<K> keys) {
    final results = <K, T>{};
    for (final key in keys) {
      results[key] = resetKey(key);
    }
    return results;
  }

  /// Resets the specified [keys] back to their initial values and awaits deletion from persistent storage.
  ///
  /// Throws a [TrooperStorageException] if storage deletion fails.
  Future<Map<K, T>> resetKeysAsync(Iterable<K> keys) async {
    final keyList = keys.toList();
    final results = await Future.wait(keyList.map((k) => resetKeyAsync(k)));
    return Map<K, T>.fromIterables(keyList, results);
  }

  @override
  Future<Map<K, T>> getAll(
    Iterable<K> keys,
    () parameter, {
    bool forceRefresh = false,
  }) async {
    final keyList = keys.toList();
    final results = await Future.wait(
      keyList.map((k) => getKey(k, forceRefresh: forceRefresh)),
    );
    return Map<K, T>.fromIterables(keyList, results);
  }

  /// Reads the value for [key], returning cached data if fresh, hydrating from L2
  /// storage if configured, or falling back to [initialValueFactory].
  Future<T> getKey(K key, {bool forceRefresh = false}) async {
    ensureNotDisposed('getKey');
    recordParam(key, _none);
    final qKey = buildQueryKey(key, _none);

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

    // 2. Hydrate from L2 Storage if configured and not yet hydrated
    if (awaitsHydration) {
      final hydration = _hydrations[key] ??= _Hydration();
      // Whatever this read would apply or delete is out of date once the value
      // has moved on while it ran.
      bool isCurrent() =>
          identical(hydration, _hydrations[key]) && !hydration.isOver;

      final stored = await _stored.restore(
        qKey,
        isCurrent: isCurrent,
        allowExpired: true,
      );
      if (!isCurrent()) return _valueOf(key);
      hydration.isOver = true;
      if (stored != null) {
        cache.putEntry(qKey, stored);
        if (telemetry.hasListeners) {
          telemetry.emit(
            CacheHitEvent(qKey, isFresh: true, metadata: stored.metadata),
          );
        }
        stream.emitData(key, stored.data, metadata: stored.metadata);
        runSideEffect(() => sideEffects?.onData?.call(key, stored.data, _none));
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

    return _valueOf(key);
  }

  /// Refreshes the value for [key] by re-reading from storage.
  Future<T> refreshKey(K key) => getKey(key, forceRefresh: true);

  /// Triggers reading or hydrating data for [key] without awaiting the result.
  void triggerKey(K key, {bool forceRefresh = false}) {
    ensureNotDisposed('triggerKey');
    getKey(key, forceRefresh: forceRefresh).ignore();
  }

  /// Watches state updates for a single [key].
  ///
  /// With [eager], a persisted value is read from storage right away.
  StatefulStream<T> watchKey(K key, {bool eager = false}) {
    ensureNotDisposed('watchKey');
    if (!stream.containsKey(key)) {
      recordParam(key, _none);
      final qKey = buildQueryKey(key, _none);
      cache.put(
        qKey,
        initialValueFactory(key),
        timeToLive: config.timeToLive,
        source: DataSource.local,
      );
      stream.emit(key, _initialStateOf(key));
    }

    if (eager && codec != null && !isHydratedKey(key)) getKey(key).ignore();

    return stream.streamOf(key);
  }

  /// Does nothing: local state is never out of date. Use [removeKeys] or
  /// [clear] to delete it.
  @override
  void invalidateKeys(Iterable<K> keys) {}

  /// Does nothing, see [invalidateKeys].
  @override
  void invalidate() {}

  @override
  Future<void> removeKeys(Iterable<K> keys) async {
    if (isDisposed) return;
    final all = keys.toSet();
    all.forEach(_hydrations.remove);
    await super.removeKeys(all);
  }

  @override
  Future<void> clear() async {
    if (isDisposed) return;
    _hydrations.clear();
    await super.clear();
  }

  /// Does nothing: local state has no source that could give another answer,
  /// and a token refresh must not wipe what the user entered.
  @override
  FutureOr<void> didChangeDependencies() {}

  @override
  Future<void> dispose() async {
    _hydrations.clear();
    await super.dispose();
  }
}

class _Hydration {
  /// Whether a read finished, or a value was set first.
  bool isOver = false;
}

class _KeyedLocalBoundAccessor<K extends Object, T> implements Accessor<T, ()> {
  const _KeyedLocalBoundAccessor(this._parent, this._key);
  final KeyedLocalTrooper<K, T> _parent;
  final K _key;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _KeyedLocalBoundAccessor<K, T> &&
          identical(other._parent, _parent) &&
          other._key == _key;

  @override
  int get hashCode => Object.hash(_parent, _key);

  @override
  StatefulStream<T> get stream => _parent.stream.streamOf(_key);

  @override
  StatefulStream<T> watch({()? initialParameter, bool eager = false}) =>
      _parent.watchKey(_key, eager: eager);

  @override
  Future<T> get(() parameter, {bool forceRefresh = false}) =>
      _parent.getKey(_key, forceRefresh: forceRefresh);

  @override
  void trigger(() parameter, {bool forceRefresh = false}) =>
      _parent.triggerKey(_key, forceRefresh: forceRefresh);

  @override
  Future<T> refresh(() parameter) => _parent.refreshKey(_key);

  @override
  StatefulData<T> current() => _parent.currentKey(_key);

  @override
  T? currentData() => _parent.currentKeyData(_key);

  @override
  void invalidate() => _parent.invalidateKey(_key);
}
