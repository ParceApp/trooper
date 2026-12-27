import 'dart:async';

import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/storage_backend.dart';
import 'package:trooper/src/storage/storage_envelope.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';

/// L2 storage access shared by single and keyed troopers.
///
/// Routes every read, write and delete through [storageFor], which keeps them
/// in order: the last write of a key wins, and nothing overtakes a purge
/// started by [purgeStorage]. A `get` right after `invalidate()` therefore never
/// sees purged data, and a write that was still running does not survive it.
mixin StorageAccess {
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

  late final _OrderedStorage? _storage = switch (persist.storage) {
    null => null,
    final storage => _OrderedStorage(storage),
  };
  bool _reportedUnstableStorageKey = false;

  /// The L2 backend to use for [key], or `null` if the data is not persisted
  /// or [key] has no stable storage key (see [QueryKey.hasStableStorageKey]).
  ///
  /// Reports the first unstable key, see [reportMistake].
  @internal
  StorageBackend? storageFor(QueryKey key) {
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

/// Delegates to a [StorageBackend] and keeps operations in order.
///
/// Backend calls may overlap and finish in any order. Here, writes and deletes
/// of one key run one after the other, so the last one wins. A purge waits for
/// those already running, and every later write or delete waits for the purge.
/// Nothing waits longer than [_maxWait] for an operation that hangs.
final class _OrderedStorage implements StorageBackend {
  _OrderedStorage(this._backend);

  static const Duration _maxWait = Duration(seconds: 5);

  final StorageBackend _backend;

  /// The last write or delete of each key that has not finished yet. Never
  /// completes with an error.
  final Map<String, Future<void>> _pendingChanges = {};

  /// The last purge that has not finished yet. Never completes with an error.
  Future<void>? _pendingPurge;

  /// Which keys the purges delete that have not finished yet.
  final List<bool Function(String key)> _purging = [];

  /// Deletes all keys matching [where]. Later writes and deletes wait for it.
  Future<void> purge(bool Function(String key) where) {
    final running = [?_pendingPurge, ..._pendingChanges.values];
    _pendingChanges.clear();
    _purging.add(where);
    final result = () async {
      if (running.isNotEmpty) await _orMaxWait(Future.wait(running));
      final keys = await _backend.getAllKeys();
      await Future.wait(keys.where(where).map(_backend.delete));
    }();
    late final Future<void> settled;
    settled = _settled(result).whenComplete(() {
      _purging.remove(where);
      if (identical(_pendingPurge, settled)) _pendingPurge = null;
    });
    _pendingPurge = settled;
    return result;
  }

  Future<R> _change<R>(String key, Future<R> Function() operation) {
    final result = _after(_pendingChanges[key] ?? _pendingPurge, operation);
    late final Future<void> settled;
    settled = _settled(result).whenComplete(() {
      if (identical(_pendingChanges[key], settled)) _pendingChanges.remove(key);
    });
    _pendingChanges[key] = settled;
    return result;
  }

  static Future<R> _after<R>(
    Future<void>? pending,
    Future<R> Function() operation,
  ) => pending == null
      ? Future.sync(operation)
      : _orMaxWait(pending).then((_) => operation());

  static Future<void> _orMaxWait(Future<void> pending) =>
      pending.then<void>((_) {}).timeout(_maxWait, onTimeout: () {});

  static Future<void> _settled(Future<Object?> operation) =>
      operation.then<void>((_) {}, onError: (_) {});

  /// Finds nothing for a key that a running purge deletes.
  @override
  Future<String?> read(String key) async =>
      _purging.any((isPurged) => isPurged(key)) ? null : _backend.read(key);

  @override
  Future<void> write(String key, String value) =>
      _change(key, () => _backend.write(key, value));

  @override
  Future<String?> delete(String key) =>
      _change(key, () => _backend.delete(key));

  @override
  Future<Set<String>> getAllKeys() =>
      _after(_pendingPurge, _backend.getAllKeys);
}
