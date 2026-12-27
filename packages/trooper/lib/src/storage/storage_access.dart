import 'dart:async';

import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/clearable.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/shared_storage.dart';
import 'package:trooper/src/storage/storage_envelope.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

/// L2 storage access shared by single and keyed troopers.
///
/// Routes every read, write and delete through [storageFor], which keeps them
/// in order: the last write of a key wins, and nothing overtakes a purge
/// started by [purgeStorage]. A `get` right after `invalidate()` therefore never
/// sees purged data, and a write that was still running does not survive it.
mixin StorageAccess implements Clearable {
  /// Where and how the data is persisted.
  ///
  /// Not typed as [Persistence] of the data: reading it from a trooper whose
  /// data type is only partly known would throw.
  @internal
  PersistenceOf<Function> get persist;

  /// How long fetched data stays fresh, in memory and persisted.
  TrooperConfig get config;

  /// Telemetry hub receiving [PersistenceErrorEvent]s.
  TelemetryHub get telemetry;

  /// Namespace whose persisted entries this trooper owns.
  String get namespace;

  late final SharedStorage? _storage = switch (persist.storage) {
    null => null,
    final storage => .of(storage),
  };
  bool _reportedUnstableStorageKey = false;

  /// Clears this trooper when its storage is cleared, until [leaveStorage].
  ///
  /// [sharedCache] is cleared as well, even after that: it can still hold the
  /// data of disposed troopers.
  @internal
  void joinStorage({CacheStore? sharedCache}) {
    final storage = _storage;
    if (storage == null) return;
    storage.attach(this, (trooper) => trooper.clear());
    if (sharedCache != null) storage.attach(sharedCache, (it) => it.clear());
  }

  /// Undoes [joinStorage].
  @internal
  void leaveStorage() => _storage?.detach(this);

  /// The storage to use for [key], or `null` if the data is not persisted
  /// or [key] has no stable storage key (see [QueryKey.hasStableStorageKey]).
  ///
  /// Reports the first unstable key, see [reportMistake].
  @internal
  SharedStorage? storageFor(QueryKey key) {
    final storage = _storage;
    if (storage == null || key.hasStableStorageKey) return storage;
    if (!_reportedUnstableStorageKey) {
      _reportedUnstableStorageKey = true;
      reportMistake(key, _unstableKeyException(key), StackTrace.current);
    }
    return null;
  }

  /// Throws a [TrooperStorageException] if the data should be persisted, but
  /// [key] has no stable storage key.
  @internal
  void ensureStorable(QueryKey key) {
    if (_storage == null || key.hasStableStorageKey) return;
    final error = _unstableKeyException(key);
    reportPersistenceError(key, error);
    throw error;
  }

  static TrooperStorageException _unstableKeyException(
    QueryKey key,
  ) => TrooperStorageException(
    '${key.describe()} is not persisted: the toString() of its parameter or '
    'key does not tell unequal values apart. Use a record of simple values '
    'such as (page: 1), or override toString().',
  );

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

  /// Like [reportPersistenceError] for an [error] that only a change of the code
  /// can fix. Debug builds also report it to the current [Zone] as an uncaught
  /// error, so that it is seen without a telemetry listener.
  @internal
  void reportMistake(
    QueryKey key,
    Object error,
    StackTrace stackTrace, [
    Duration duration = Duration.zero,
  ]) {
    reportPersistenceError(key, error, stackTrace, duration);
    assert(() {
      Zone.current.handleUncaughtError(error, stackTrace);
      return true;
    }());
  }

  /// Serializes local state for [key], or returns `null` if it is not
  /// persisted.
  ///
  /// The entry never expires: local state has no source to fetch it from again,
  /// so `TrooperConfig.timeToLive` only limits fetched data.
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
    SharedStorage storage,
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
    SharedStorage storage,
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
  void deleteStored(SharedStorage storage, QueryKey key) {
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
  Future<void> deleteStoredAsync(SharedStorage storage, QueryKey key) async {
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

  /// Deletes every persisted entry of [namespace], including entries written
  /// in earlier sessions, optionally narrowed by [where].
  ///
  /// Completes when they are deleted. Never fails; failures are reported as
  /// [PersistenceErrorEvent].
  @internal
  Future<void> purgeStorage({bool Function(String storageKey)? where}) async {
    final storage = _storage;
    if (storage == null) return;
    final prefix = QueryKey.storagePrefix(namespace);
    final stopwatch = Stopwatch()..start();
    try {
      await storage.purge(
        (k) => k.startsWith(prefix) && (where == null || where(k)),
      );
    } catch (error, stackTrace) {
      reportPersistenceError(
        QueryKey(namespace, const ()),
        error,
        stackTrace,
        stopwatch.elapsed,
      );
    }
  }
}
