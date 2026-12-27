import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/storage/shared_storage.dart';
import 'package:trooper/src/storage/storage_backend.dart';

/// Deletes what troopers persisted, for example on logout.
///
/// ```dart
/// late final orders = query<List<Order>, ()>(
///   ...,
///   persist: storage.jsonList(Order.fromJson),
/// );
/// late final theme = local<ThemeMode, ()>(
///   ...,
///   persist: storage.scope('device').enumeration(ThemeMode.values),
/// );
///
/// await storage.clear(); // Deletes the orders, keeps the theme.
/// ```
extension StorageScopes on StorageBackend {
  /// A part of this storage that [clear] of this storage leaves alone.
  ///
  /// Use it for data that outlives the user, such as a theme, or name every
  /// lifetime: `storage.scope('session')` and `storage.scope('device')`. A scope
  /// is a storage of its own. It has its own [clear], and the same [name] always
  /// returns the same scope.
  StorageBackend scope(String name) => SharedStorage.of(this).scope(name);

  /// Deletes everything that was persisted in this storage, except for what is
  /// in a [scope] of it.
  ///
  /// Running troopers are empty at once. Their requests are cancelled, and
  /// nothing is loaded again. Then the stored entries are deleted, also those of
  /// troopers that were not used since the app started. Other data that the app
  /// keeps in the storage stays.
  ///
  /// Troopers without `persist:` are cleared as well if their controller belongs
  /// to this storage, see `TrooperController.clearWith`.
  ///
  /// Throws a [TrooperStorageException] if something could not be deleted,
  /// because private data may then still be there. Call it again in that case.
  Future<void> clear() => SharedStorage.of(this).clear();
}
