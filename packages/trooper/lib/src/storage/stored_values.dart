import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/storage_access.dart';
import 'package:trooper/src/storage/storage_envelope.dart';

/// The persisted (L2) values of one trooper.
///
/// Reading and writing never throws: failures are reported as
/// `PersistenceErrorEvent` and the trooper continues without L2.
final class StoredValues<T> {
  /// Creates the L2 access of [_owner]. Without a [_codec] nothing is stored.
  StoredValues(this._owner, this._codec);

  static const Duration _maxReadTime = Duration(seconds: 5);

  final StorageAccess _owner;
  final TrooperCodec<T>? _codec;

  /// Whether values of [key] are persisted at all.
  bool isEnabledFor(QueryKey key) =>
      _codec != null && _owner.storageFor(key) != null;

  /// Reads the persisted entry of [key], or `null` if there is none to use.
  ///
  /// [isCurrent] tells whether the caller still wants the value once the read
  /// is done. If not, the entry is neither returned nor deleted, because it may
  /// have been replaced in the meantime.
  ///
  /// A read that takes longer than the configured timeout, or [_maxReadTime],
  /// counts as a miss: a storage that hangs must not block the source.
  Future<CacheEntry<T>?> restore(
    QueryKey key, {
    required bool Function() isCurrent,
    required bool allowExpired,
  }) async {
    final storage = _owner.storageFor(key);
    final codec = _codec;
    if (storage == null || codec == null) return null;

    final timeout = _owner.config.timeout ?? _maxReadTime;
    try {
      final serialized = await storage
          .read(key.storageKey)
          .timeout(
            timeout,
            onTimeout: () => throw TrooperTimeoutException(
              timeout: timeout,
              message:
                  'Reading ${key.describe()} from storage took longer than '
                  '${timeout.inMilliseconds} ms.',
            ),
          );
      if (!isCurrent() || serialized == null) return null;

      final envelope = StorageEnvelope.tryDecode(serialized);
      if (envelope == null) {
        _owner.discardStored(storage, key);
        return null;
      }
      if (envelope.isExpired && !allowExpired) {
        _owner.deleteStored(storage, key);
        return null;
      }
      return CacheEntry<T>(
        codec.decode(envelope.payload),
        createdAt: envelope.createdAt,
        expiresAt: envelope.expiresAt,
        timeToLive: envelope.timeToLive,
        source: DataSource.storage,
      );
    } on TrooperTimeoutException catch (error, stackTrace) {
      // The entry may be fine, so it stays.
      _owner.reportPersistenceError(key, error, stackTrace, timeout);
      return null;
    } catch (error, stackTrace) {
      if (isCurrent()) _owner.discardStored(storage, key, error, stackTrace);
      return null;
    }
  }

  /// Persists [value] in the background.
  void save(QueryKey key, T value, {Stopwatch? stopwatch}) {
    final storage = _owner.storageFor(key);
    final codec = _codec;
    if (storage == null || codec == null) return;

    final config = _owner.config;
    try {
      final payload = codec.encode(value);
      final now = DateTime.now();
      final envelope = StorageEnvelope(
        payload: payload,
        createdAt: now,
        expiresAt: config.hasCache ? now.add(config.timeToLive) : null,
        timeToLiveMillis: config.hasCache
            ? config.timeToLive.inMilliseconds
            : null,
      );
      _owner.writeStored(storage, key, envelope.encode(), stopwatch: stopwatch);
    } catch (error, stackTrace) {
      _owner.reportPersistenceError(
        key,
        error,
        stackTrace,
        stopwatch?.elapsed ?? Duration.zero,
      );
    }
  }
}
