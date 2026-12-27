import 'dart:async';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/storage_envelope.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';
import 'package:trooper/types/parameter.dart';

/// A [KeyedTrooper] managing in-memory mutable local application or UI state per key.
///
/// Designed for keyed collections of client-side state, drafts, input forms, or dynamic filters.
/// Provides:
/// - In-memory state tracking per entity [K].
/// - Optional asynchronous persistence and hydration via [codec] and [StorageBackend].
/// - Fine-grained reactive streams per key as well as aggregate collection watching.
///
/// ### Example:
/// ```dart
/// final drafts = KeyedLocalTrooper<String, String, ()>(
///   namespace: 'chat_drafts',
///   initialValue: '',
///   codec: TrooperCodec.string,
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
    required super.namespace,
    required T initialValue,
    super.config,
    super.cache,
    super.sideEffects,
    this.codec,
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
    this.codec,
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

  /// Function generating baseline initial value for any given key.
  final T Function(K key) initialValueFactory;

  /// Optional codec for persistent L2 storage synchronization.
  final TrooperCodec<T>? codec;

  final Set<K> _hydratedKeys = {};

  /// One token per key whose reads have not been invalidated. Invalidating drops
  /// the token, so a read that remembers it can tell it is out of date, even if
  /// the key was set first and [_hydratedKeys] no longer shows that.
  final Map<K, Object> _hydrationTokens = {};

  /// Whether hydration of [key] from L2 storage is over, because a read finished
  /// or because [setKey] replaced its state first.
  bool isHydratedKey(K key) => _hydratedKeys.contains(key);

  /// Returns the baseline initial value for [key].
  T initialValueOf(K key) => initialValueFactory(key);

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
    ensureNotDisposed('setKey');
    _hydratedKeys.add(key);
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

    final storage = storageFor(qKey);
    final currentCodec = codec;
    if (storage != null && currentCodec != null) {
      try {
        final serialized = currentCodec.encode(value);
        final now = DateTime.now();
        final envelope = StorageEnvelope(
          payload: serialized,
          createdAt: now,
          expiresAt: config.hasCache ? now.add(config.timeToLive) : null,
          timeToLiveMillis: config.hasCache
              ? config.timeToLive.inMilliseconds
              : null,
        );
        writeStored(storage, qKey, envelope.encode());
      } catch (error, stackTrace) {
        reportPersistenceError(qKey, error, stackTrace);
        if (error is TrooperCodecException) rethrow;
        throw TrooperStorageException(
          'Failed to serialize state for ${qKey.name}',
          error: error,
        );
      }
    }
    return value;
  }

  /// Sets [value] for [key] in memory and awaits asynchronous persistence to [StorageBackend],
  /// throwing a [TrooperStorageException] if writing to persistent storage fails
  /// or a [TrooperCodecException] if the codec cannot encode [value].
  Future<T> setKeyAsync(K key, T value, P parameter) async {
    setKey(key, value, parameter);
    final qKey = buildQueryKey(key, parameter);
    final storage = storageFor(qKey);
    final currentCodec = codec;
    if (storage != null && currentCodec != null) {
      try {
        final serialized = currentCodec.encode(value);
        final now = DateTime.now();
        final envelope = StorageEnvelope(
          payload: serialized,
          createdAt: now,
          expiresAt: config.hasCache ? now.add(config.timeToLive) : null,
          timeToLiveMillis: config.hasCache
              ? config.timeToLive.inMilliseconds
              : null,
        );
        await storage.write(qKey.storageKey, envelope.encode());
      } catch (error, stackTrace) {
        reportPersistenceError(qKey, error, stackTrace);
        if (error is TrooperCodecException) rethrow;
        throw TrooperStorageException(
          'Failed to persist state for ${qKey.name} to storage backend',
          error: error,
        );
      }
    }
    return value;
  }

  /// Updates the state for [key] by applying [transform] to its current value
  /// and returns the updated value.
  ///
  /// Before hydration the current value is not yet the persisted one, and the
  /// result replaces it as described on [setKey]. Await [getKey] first to
  /// transform persisted state.
  T updateKey(K key, T Function(T current) transform, P parameter) {
    final current = currentKeyData(key) ?? initialValueFactory(key);
    final updated = transform(current);
    setKey(key, updated, parameter);
    return updated;
  }

  /// Resets the state for [key] back to its initial value, deletes persistent storage,
  /// and returns the initial value.
  T resetKey(K key, P parameter) {
    ensureNotDisposed('resetKey');
    final initial = initialValueFactory(key);
    setKey(key, initial, parameter);

    final qKey = buildQueryKey(key, parameter);
    final storage = storageFor(qKey);
    if (storage != null) {
      deleteStored(storage, qKey);
    }
    return initial;
  }

  /// Resets state for [key] back to its initial value and awaits deletion from persistent storage,
  /// throwing a [TrooperStorageException] if storage deletion fails.
  Future<T> resetKeyAsync(K key, P parameter) async {
    resetKey(key, parameter);
    final qKey = buildQueryKey(key, parameter);
    final storage = storageFor(qKey);
    if (storage != null) {
      try {
        await storage.delete(qKey.storageKey);
      } catch (error, stackTrace) {
        reportPersistenceError(qKey, error, stackTrace);
        throw TrooperStorageException(
          'Failed to delete persisted state for ${qKey.name} from storage backend',
          error: error,
        );
      }
    }
    return initialValueFactory(key);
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
  Future<T> getKey(K key, P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('getKey');
    recordParam(key, parameter);
    final qKey = buildQueryKey(key, parameter);

    // 1. Check L1 Memory Cache (local state is always kept in memory)
    if (!forceRefresh) {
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
    if (!_hydratedKeys.contains(key) &&
        storageFor(qKey) != null &&
        codec != null) {
      final storage = storageFor(qKey)!;
      final currentCodec = codec!;
      final token = _hydrationTokens.putIfAbsent(key, Object.new);
      // Whatever this read would apply or delete is out of date once the key
      // has moved on while it ran.
      bool superseded() =>
          _hydratedKeys.contains(key) ||
          !identical(_hydrationTokens[key], token);

      try {
        final serialized = await storage.read(qKey.storageKey);
        if (superseded()) {
          return currentKeyData(key) ?? initialValueFactory(key);
        }
        if (serialized != null) {
          final envelope = StorageEnvelope.tryDecode(serialized);
          if (envelope == null) {
            discardStored(storage, qKey);
          } else if (envelope.isExpired) {
            deleteStored(storage, qKey);
          } else {
            final decoded = currentCodec.decode(envelope.payload);
            final entry = CacheEntry<T>(
              decoded,
              createdAt: envelope.createdAt,
              expiresAt: envelope.expiresAt,
              timeToLive: envelope.timeToLive,
              source: DataSource.storage,
            );
            cache.putEntry(qKey, entry);
            if (telemetry.hasListeners) {
              telemetry.emit(
                CacheHitEvent(qKey, isFresh: true, metadata: entry.metadata),
              );
            }
            stream.emitData(key, decoded, metadata: entry.metadata);
            runSideEffect(
              () => sideEffects?.onData?.call(key, decoded, parameter),
            );
            _hydratedKeys.add(key);
            return decoded;
          }
        }
      } catch (error, stackTrace) {
        if (superseded()) {
          return currentKeyData(key) ?? initialValueFactory(key);
        }
        discardStored(storage, qKey, error, stackTrace);
      }

      _hydratedKeys.add(key);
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

    return currentKeyData(key) ?? initialValueFactory(key);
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
        !_hydratedKeys.contains(key) &&
        config.storage != null &&
        codec != null) {
      getKey(key, initialParameter).ignore();
    }

    return stream.streamOf(key);
  }

  /// Returns the current state for [key] synchronously.
  ///
  /// A key that was never set reports [initialValueOf] as [DataLoaded].
  @override
  StatefulData<T> currentKey(K key) {
    if (stream.containsKey(key)) {
      return stream.stateOf(key);
    }
    return _initialStateOf(key);
  }

  @override
  T? currentKeyData(K key) => stream.containsKey(key)
      ? stream.stateOf(key).dataOrNull
      : initialValueFactory(key);

  /// Drops the cached and persisted values of [keys] and shows their initial
  /// values again.
  @override
  void invalidateKeys(Iterable<K> keys) {
    if (isDisposed) return;
    final all = keys.toSet();
    super.invalidateKeys(all);
    _forgetUnwatched(all);
    _hydratedKeys.removeAll(all);
    all.forEach(_hydrationTokens.remove);
  }

  /// Drops all cached and persisted values and shows the initial values again.
  @override
  void invalidate() {
    if (isDisposed) return;
    super.invalidate();
    _forgetUnwatched(stream.activeKeys);
    _hydratedKeys.clear();
    _hydrationTokens.clear();
  }

  /// Removes [keys] nobody listens to, so that collections do not list an entry
  /// that only has its initial value.
  void _forgetUnwatched(Set<K> keys) => stream.removeKeys([
    for (final key in keys)
      if (!stream.hasKeyListeners(key)) key,
  ]).ignore();

  @override
  Future<void> removeKeys(Iterable<K> keys) async {
    if (isDisposed) return;
    final all = keys.toSet();
    _hydratedKeys.removeAll(all);
    all.forEach(_hydrationTokens.remove);
    await super.removeKeys(all);
  }

  @override
  Future<void> clearAll() async {
    if (isDisposed) return;
    _hydratedKeys.clear();
    _hydrationTokens.clear();
    await super.clearAll();
  }

  /// Does nothing: local state has no source that could give another answer,
  /// and a token refresh must not wipe what the user entered.
  @override
  FutureOr<void> didChangeDependencies() {}

  @override
  Future<void> dispose() async {
    _hydratedKeys.clear();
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
