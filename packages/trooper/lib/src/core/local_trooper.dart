import 'dart:async';

import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/trooper.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

/// A [Trooper] managing in-memory mutable local application or UI state.
///
/// Unlike query troopers that fetch from external networks, a [LocalTrooper] holds
/// an authoritative in-memory state that can be synchronously updated via [set],
/// [update], and [reset], with optional persistent backing via [persist].
///
/// Implements [Accessor], so widgets can consume and watch it identically to remote queries.
///
/// ### Example:
/// ```dart
/// final themeTrooper = LocalTrooper<String>(
///   namespace: 'app_theme',
///   initialValue: 'system',
///   persist: storage.string,
/// );
///
/// // Read or watch:
/// print(themeTrooper.currentData()); // 'system'
///
/// // Update:
/// themeTrooper.set('dark');
///
/// // Functional update:
/// themeTrooper.update((theme) => theme == 'dark' ? 'light' : 'dark');
///
/// // Reset back to initial value:
/// themeTrooper.reset();
/// ```
final class LocalTrooper<T> extends Trooper<T, ()> {
  /// Creates a [LocalTrooper] with the specified [initialValue].
  LocalTrooper({
    required super.namespace,
    required this.initialValue,
    Persistence<T> this.persist = Persistence.none,
    super.config,
    super.sideEffects,
    super.cache,
    super.queryQueue,
    super.telemetry,
  }) : super(
         initialState: DataLoaded(
           initialValue,
           metadata: DataMetadata.now(source: DataSource.local),
         ),
       ) {
    cache.put(
      _key,
      initialValue,
      timeToLive: config.timeToLive,
      source: DataSource.local,
    );
  }

  // Local state is loaded from nowhere, so it has no parameter.
  static const _none = ();
  late final QueryKey _key = buildQueryKey(_none);

  /// The default baseline value restored when [reset] is called.
  final T initialValue;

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

  bool _isHydrated = false;
  int _clears = 0;

  /// Whether hydration from L2 storage is over, because a read finished or
  /// because [set] replaced the state first.
  bool get isHydrated => _isHydrated;

  // Local state is never loading and never fails. Unlike currentData(), this
  // tells a value of null from no value.
  T get _value => (streamController.currentState as DataLoaded<T>).data;

  /// Sets the in-memory value directly, updates the cache, emits on the stream,
  /// and returns the newly set [value].
  ///
  /// [value] wins over persisted state: it ends hydration, so a storage read
  /// that is still running is discarded and no new one starts. To build
  /// [value] from persisted state, await [get] first; otherwise the persisted
  /// state is replaced without having been seen.
  T set(T value) {
    _apply(value);
    final entry = encodeLocalState(_key, codec, value);
    if (entry != null) writeStored(storageFor(_key)!, _key, entry);
    return value;
  }

  /// Sets [value] in memory and awaits asynchronous persistence to [StorageBackend],
  /// throwing a [TrooperStorageException] if writing to persistent storage fails
  /// or a [TrooperCodecException] if the codec cannot encode [value].
  Future<T> setAsync(T value) async {
    _apply(value);
    final entry = encodeLocalState(_key, codec, value);
    if (entry != null) await writeStoredAsync(storageFor(_key)!, _key, entry);
    return value;
  }

  void _apply(T value) {
    ensureNotDisposed('set');
    _isHydrated = true;
    cache.put(
      _key,
      value,
      timeToLive: config.timeToLive,
      source: DataSource.local,
    );

    final entry = cache.getEntry<T>(_key);
    streamController.emitData(value, metadata: entry?.metadata);

    if (telemetry.hasListeners) {
      telemetry.emit(
        RequestCompletedEvent(
          _key,
          duration: Duration.zero,
          source: DataSource.local,
        ),
      );
    }

    runSideEffect(() => sideEffects?.onData?.call(value, _none));
  }

  /// Updates the local state by applying [transform] to the current value
  /// and returns the updated value.
  ///
  /// Before hydration the current value is not yet the persisted one, and the
  /// result replaces it as described on [set]. Await [get] first to transform
  /// persisted state.
  T update(T Function(T current) transform) => set(transform(_value));

  /// Resets the state back to [initialValue], deletes persisted storage,
  /// and returns [initialValue].
  T reset() {
    ensureNotDisposed('reset');
    _apply(initialValue);
    final storage = storageFor(_key);
    if (storage != null) deleteStored(storage, _key);
    return initialValue;
  }

  /// Resets state back to [initialValue] and awaits deletion from persistent storage,
  /// throwing a [TrooperStorageException] if storage deletion fails.
  Future<T> resetAsync() async {
    ensureNotDisposed('reset');
    _apply(initialValue);
    final storage = storageFor(_key);
    if (storage != null) await deleteStoredAsync(storage, _key);
    return initialValue;
  }

  /// Returns the value, reading it from storage the first time if it is persisted.
  ///
  /// Use [currentData] to read it right away. The empty parameter comes from
  /// [Accessor], through which widgets read every kind of trooper.
  /// [forceRefresh] is ignored, because local state is never out of date.
  @override
  Future<T> get(() parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('get');
    if (_isHydrated || codec == null) return _value;

    // Whatever this read would apply or delete is out of date once the value has
    // moved on while it ran.
    final clears = _clears;
    bool isCurrent() => !_isHydrated && clears == _clears && !isDisposed;

    final stored = await _stored.restore(
      _key,
      isCurrent: isCurrent,
      allowExpired: true,
    );
    if (!isCurrent()) return _value;

    _isHydrated = true;
    if (stored == null) return _value;

    cache.putEntry(_key, stored);
    streamController.emitData(stored.data, metadata: stored.metadata);
    runSideEffect(() => sideEffects?.onData?.call(stored.data, _none));
    return stored.data;
  }

  @override
  StatefulStream<T> watch({()? initialParameter, bool eager = false}) {
    ensureNotDisposed('watch');
    if (eager) get(_none).ignore();
    return streamController.stream;
  }

  /// Hydrates the local state from persistent L2 storage if configured and not yet hydrated.
  @override
  Future<void> initialize() async {
    if (!isDisposed) await get(_none);
  }

  /// No-op for local in-memory troopers.
  @override
  FutureOr<void> recover() {}

  /// Does nothing: local state is never out of date. Use [clear] to delete it.
  @override
  void invalidate() {}

  /// Deletes the cached and persisted value and shows [initialValue] again.
  @override
  void clear() {
    if (isDisposed) return;
    _isHydrated = false;
    _clears++;
    super.clear();
  }

  /// Does nothing: local state has no source that could give another answer,
  /// and a token refresh must not wipe what the user entered.
  @override
  FutureOr<void> didChangeDependencies() {}
}
