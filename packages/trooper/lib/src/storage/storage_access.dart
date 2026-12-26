import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/storage_backend.dart';
import 'package:trooper/src/storage/storage_envelope.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

/// L2 storage access shared by single and keyed troopers.
///
/// Routes every read, write and delete through [storageFor], which holds
/// them back while a purge started by [purgeStorage] is still running. A
/// `get` right after `invalidate()` therefore never sees purged data.
mixin StorageAccess {
  /// Configuration providing the [TrooperConfig.storage] backend.
  TrooperConfig get config;

  /// Telemetry hub receiving [PersistenceErrorEvent]s.
  TelemetryHub get telemetry;

  /// Namespace whose persisted entries this trooper owns.
  String get namespace;

  late final _PurgeAwareStorage? _storage = config.storage == null
      ? null
      : _PurgeAwareStorage(config.storage!);
  bool _reportedUnstableStorageKey = false;

  /// The L2 backend to use for [key], or `null` if no storage is configured
  /// or [key] has no stable storage key (see [QueryKey.hasStableStorageKey]).
  ///
  /// Reports the first unstable key as a [PersistenceErrorEvent].
  @internal
  StorageBackend? storageFor(QueryKey key) {
    final storage = _storage;
    if (storage == null || key.hasStableStorageKey) return storage;
    if (!_reportedUnstableStorageKey) {
      _reportedUnstableStorageKey = true;
      telemetry.emit(
        PersistenceErrorEvent(
          key,
          error: TrooperStorageException(
            'L2 storage skipped for ${key.describe()}: parameter or key has '
            'no stable toString(), so unequal values would share a storage key.',
          ),
          duration: Duration.zero,
        ),
      );
    }
    return null;
  }

  /// Reports a failed persistence operation for [key] as a
  /// [PersistenceErrorEvent].
  @internal
  void reportPersistenceError(
    QueryKey key,
    Object error, [
    StackTrace? stackTrace,
    Duration duration = Duration.zero,
  ]) {
    telemetry.emit(
      PersistenceErrorEvent(
        key,
        error: error,
        duration: duration,
        stackTrace: stackTrace,
      ),
    );
  }

  /// Serializes local state for [key], or returns `null` if it is not
  /// persisted.
  ///
  /// The entry never expires: local state has no source to fetch it from again,
  /// so [TrooperConfig.timeToLive] only limits fetched data.
  ///
  /// Reports and rethrows a failing [codec].
  @internal
  String? encodeLocalState<S>(QueryKey key, TrooperCodec<S>? codec, S value) {
    if (codec == null || storageFor(key) == null) return null;
    try {
      return StorageEnvelope(
        payload: codec.encode(value),
        createdAt: DateTime.now(),
      ).encode();
    } catch (error, stackTrace) {
      reportPersistenceError(key, error, stackTrace);
      if (error is TrooperCodecException) rethrow;
      throw TrooperStorageException(
        'Failed to serialize state for ${key.name}',
        error: error,
      );
    }
  }

  /// Like [writeStored], but completes when [value] is written and throws a
  /// [TrooperStorageException] if that fails.
  @internal
  Future<void> writeStoredAsync(
    StorageBackend storage,
    QueryKey key,
    String value,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      await storage.write(key.storageKey, value);
    } catch (error, stackTrace) {
      reportPersistenceError(key, error, stackTrace, stopwatch.elapsed);
      throw TrooperStorageException(
        'Failed to persist state for ${key.name} to storage backend',
        error: error,
      );
    }
  }

  /// Writes [value] for [key] in the background; failures are reported.
  @internal
  void writeStored(
    StorageBackend storage,
    QueryKey key,
    String value, {
    Stopwatch? stopwatch,
  }) {
    final watch = stopwatch ?? (Stopwatch()..start());
    storage
        .write(key.storageKey, value)
        .catchError(
          (Object error, StackTrace stackTrace) =>
              reportPersistenceError(key, error, stackTrace, watch.elapsed),
        );
  }

  /// Deletes the entry for [key] in the background; failures are reported.
  @internal
  void deleteStored(StorageBackend storage, QueryKey key) {
    final stopwatch = Stopwatch()..start();
    storage
        .delete(key.storageKey)
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stackTrace) =>
              reportPersistenceError(key, error, stackTrace, stopwatch.elapsed),
        );
  }

  /// Like [deleteStored], but completes when the entry is deleted and throws a
  /// [TrooperStorageException] if that fails.
  @internal
  Future<void> deleteStoredAsync(StorageBackend storage, QueryKey key) async {
    final stopwatch = Stopwatch()..start();
    try {
      await storage.delete(key.storageKey);
    } catch (error, stackTrace) {
      reportPersistenceError(key, error, stackTrace, stopwatch.elapsed);
      throw TrooperStorageException(
        'Failed to delete persisted state for ${key.name} from storage backend',
        error: error,
      );
    }
  }

  /// Reports why the entry for [key] could not be restored and deletes it.
  ///
  /// Without [error], the entry was not a readable envelope of the current
  /// version (see [StorageEnvelope.tryDecode]).
  @internal
  void discardStored(
    StorageBackend storage,
    QueryKey key, [
    Object? error,
    StackTrace? stackTrace,
  ]) {
    reportPersistenceError(
      key,
      error ??
          TrooperStorageException(
            'Discarded the L2 entry for ${key.describe()}: it is not a '
            'readable envelope of version ${StorageEnvelope.currentVersion}.',
          ),
      stackTrace,
    );
    deleteStored(storage, key);
  }

  /// Deletes every persisted entry of [namespace], including entries written
  /// in earlier sessions, optionally narrowed by [where].
  ///
  /// Runs in the background; failures are reported as [PersistenceErrorEvent].
  @internal
  void purgeStorage({bool Function(String storageKey)? where}) {
    final storage = _storage;
    if (storage == null) return;
    final prefix = QueryKey.storagePrefix(namespace);
    final stopwatch = Stopwatch()..start();
    storage
        .purge((k) => k.startsWith(prefix) && (where == null || where(k)))
        .catchError(
          (Object error, StackTrace stackTrace) => reportPersistenceError(
            QueryKey(namespace, const ()),
            error,
            stackTrace,
            stopwatch.elapsed,
          ),
        );
  }
}

/// Delegates to a [StorageBackend] and holds operations back while a purge
/// is running.
final class _PurgeAwareStorage implements StorageBackend {
  _PurgeAwareStorage(this._backend);

  final StorageBackend _backend;
  Future<void>? _pendingPurge;

  /// Deletes all keys matching [where]. Later operations wait for it.
  Future<void> purge(bool Function(String key) where) {
    final previous = _pendingPurge;
    late final Future<void> current;
    current =
        (() async {
          if (previous != null) {
            try {
              await previous;
            } catch (_) {
              // Reported by the purge that failed.
            }
          }
          final keys = await _backend.getAllKeys();
          await Future.wait(keys.where(where).map(_backend.delete));
        })().whenComplete(() {
          if (identical(_pendingPurge, current)) _pendingPurge = null;
        });
    _pendingPurge = current;
    return current;
  }

  Future<R> _afterPurge<R>(Future<R> Function() operation) {
    final pending = _pendingPurge;
    if (pending == null) return operation();
    return pending.then((_) => operation(), onError: (_) => operation());
  }

  @override
  Future<String?> read(String key) => _afterPurge(() => _backend.read(key));

  @override
  Future<void> write(String key, String value) =>
      _afterPurge(() => _backend.write(key, value));

  @override
  Future<String?> delete(String key) => _afterPurge(() => _backend.delete(key));

  @override
  Future<Set<String>> getAllKeys() => _afterPurge(_backend.getAllKeys);
}
