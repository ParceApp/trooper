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
import 'package:trooper/types/parameter.dart';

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
/// final themeTrooper = LocalTrooper<String, ()>(
///   namespace: 'app_theme',
///   initialValue: 'system',
///   persist: storage.string,
/// );
///
/// // Read or watch:
/// print(themeTrooper.currentData(())); // 'system'
///
/// // Update:
/// themeTrooper.set('dark', ());
///
/// // Functional update:
/// themeTrooper.update((theme) => theme == 'dark' ? 'light' : 'dark', ());
///
/// // Reset back to initial value:
/// themeTrooper.reset(());
/// ```
final class LocalTrooper<T, P extends Parameter> extends Trooper<T, P> {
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
    if (const () is P) {
      final key = buildQueryKey(const () as P);
      cache.put(
        key,
        initialValue,
        timeToLive: config.timeToLive,
        source: DataSource.local,
      );
    }
  }

  /// The default baseline value restored when [reset] is called.
  final T initialValue;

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

  /// The parameter of a parameterless trooper, known without any call.
  P? get _emptyParam => const () is P ? const () as P : null;

  /// The value of every parameter that was set or read from storage. A new map
  /// after each [clear], so that a read still running notices it.
  Map<P, T> _values = {};

  /// Whether hydration from L2 storage is over for the last used parameter,
  /// because a read finished or because [set] replaced the state first.
  bool get isHydrated => _values.containsKey(lastParam ?? _emptyParam);

  /// Sets the in-memory value directly, updates the cache, emits on the stream,
  /// and returns the newly set [value].
  ///
  /// [value] wins over persisted state: it ends hydration, so a storage read
  /// that is still running is discarded and no new one starts. To build
  /// [value] from persisted state, await [get] first; otherwise the persisted
  /// state is replaced without having been seen.
  @override
  T set(T value, P parameter) {
    final key = _apply(value, parameter);
    final entry = encodeLocalState(key, codec, value);
    if (entry != null) writeStored(storageFor(key)!, key, entry);
    return value;
  }

  /// Sets [value] in memory and awaits asynchronous persistence to [StorageBackend],
  /// throwing a [TrooperStorageException] if writing to persistent storage fails
  /// or is not possible for [parameter] (see [QueryKey.hasStableStorageKey]),
  /// or a [TrooperCodecException] if the codec cannot encode [value].
  Future<T> setAsync(T value, P parameter) async {
    final key = _apply(value, parameter);
    ensureStorable(key);
    final entry = encodeLocalState(key, codec, value);
    if (entry != null) await writeStoredAsync(storageFor(key)!, key, entry);
    return value;
  }

  /// Replaces the in-memory state and returns the key it is stored under.
  QueryKey _apply(T value, P parameter) {
    ensureNotDisposed('set');
    _values[parameter] = value;
    recordParam(parameter);
    final key = buildQueryKey(parameter);

    cache.put(
      key,
      value,
      timeToLive: config.timeToLive,
      source: DataSource.local,
    );

    final entry = cache.getEntry<T>(key);
    streamController.emitData(value, metadata: entry?.metadata);

    if (telemetry.hasListeners) {
      telemetry.emit(
        RequestCompletedEvent(
          key,
          duration: Duration.zero,
          source: DataSource.local,
        ),
      );
    }

    runSideEffect(() => sideEffects?.onData?.call(value, parameter));
    return key;
  }

  /// The value of [parameter], or [initialValue] if it has none yet.
  T _valueOf(P parameter) =>
      _values.containsKey(parameter) ? _values[parameter] as T : initialValue;

  /// Updates the local state by applying [transform] to the current value of
  /// [parameter] and returns the updated value.
  ///
  /// Before hydration the current value is not yet the persisted one, and the
  /// result replaces it as described on [set]. Await [get] first to transform
  /// persisted state.
  T update(T Function(T current) transform, P parameter) =>
      set(transform(_valueOf(parameter)), parameter);

  /// Resets the state back to [initialValue], deletes persisted storage,
  /// and returns [initialValue].
  T reset(P parameter) {
    ensureNotDisposed('reset');
    final key = _apply(initialValue, parameter);
    final storage = storageFor(key);
    if (storage != null) deleteStored(storage, key);
    return initialValue;
  }

  /// Resets state back to [initialValue] and awaits deletion from persistent storage,
  /// throwing a [TrooperStorageException] if storage deletion fails.
  Future<T> resetAsync(P parameter) async {
    ensureNotDisposed('reset');
    final key = _apply(initialValue, parameter);
    final storage = storageFor(key);
    if (storage != null) await deleteStoredAsync(storage, key);
    return initialValue;
  }

  /// Reads the value for [parameter] from memory or, the first time, from
  /// storage. Without either it is [initialValue].
  ///
  /// Every parameter has its own value. The stream shows that of the last used
  /// one.
  ///
  /// [forceRefresh] is ignored for local troopers, as they are authoritative in-memory state.
  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('get');
    final isOtherParameter = isParamChanged(parameter);
    recordParam(parameter);
    if (isOtherParameter) {
      streamController.emitData(
        _valueOf(parameter),
        metadata: DataMetadata.now(source: DataSource.local),
      );
    }

    final key = buildQueryKey(parameter);
    if (_values.containsKey(parameter) || !_stored.isEnabledFor(key)) {
      return _valueOf(parameter);
    }

    // Whatever this read would apply or delete is out of date once the value has
    // moved on while it ran.
    final values = _values;
    bool isCurrent() =>
        identical(values, _values) &&
        !values.containsKey(parameter) &&
        !isDisposed;

    final stored = await _stored.restore(
      key,
      isCurrent: isCurrent,
      allowExpired: true,
    );
    if (!isCurrent()) return _valueOf(parameter);
    if (stored == null) return values[parameter] = initialValue;

    values[parameter] = stored.data;
    cache.putEntry(key, stored);
    if (parameter == lastParam) {
      streamController.emitData(stored.data, metadata: stored.metadata);
    }
    runSideEffect(() => sideEffects?.onData?.call(stored.data, parameter));
    return stored.data;
  }

  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watch');
    if (eager && initialParameter != null) {
      get(initialParameter).ignore();
    }
    return streamController.stream;
  }

  /// Hydrates the local state from persistent L2 storage if configured and not yet hydrated.
  ///
  /// With a parameter type other than `()`, state is hydrated for [lastParam],
  /// so nothing happens before the first [get] or eager [watch].
  @override
  Future<void> initialize() async {
    if (isDisposed) return;
    final param = lastParam ?? _emptyParam;
    if (param != null) await get(param);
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
    _values = {};
    super.clear();
  }

  /// Does nothing: local state has no source that could give another answer,
  /// and a token refresh must not wipe what the user entered.
  @override
  FutureOr<void> didChangeDependencies() {}
}
