import 'dart:async';

import 'package:meta/meta.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/shared_storage.dart';
import 'package:trooper/src/storage/storage_envelope.dart';

/// The base class of asynchronous key-value persistence backends (L2 storage).
///
/// Extended by adapters for SharedPreferences, SQLite, Hive, local files, etc.
/// Allows queries to persist data across application restarts.
///
/// An adapter writes the four methods [read], [write], [delete] and
/// [getAllKeys]. Trooper adds what the app calls:
///
/// ```dart
/// late final orders = query<List<Order>, ()>(
///   ...,
///   persist: storage.jsonList(Order.fromJson),
/// );
/// late final theme = local<ThemeMode>(
///   ...,
///   persist: storage.scope('device').enumeration(ThemeMode.values),
/// );
///
/// await storage.clear(); // Deletes the orders, keeps the theme.
/// ```
///
/// ### Contract
/// - **Errors:** every method may throw or complete with an error. Trooper
///   catches each failure, reports it as a `PersistenceErrorEvent` (with a
///   [TrooperStorageException] where Trooper itself detects the problem) and
///   continues without L2; a failing backend never fails a read.
/// - **Concurrency:** calls can overlap. Trooper runs its writes and deletes of
///   one key one after the other, so the last one wins; a read can overlap with
///   them. A purge (`invalidate()`, `clear()`) waits for running writes, and
///   later writes wait for the purge. Create one backend object and share it:
///   two objects over the same store do not wait for each other.
/// - **Shared backends:** the backend may also hold data of the app. Trooper
///   only reads, writes and deletes keys that start with
///   [QueryKey.storagePrefix] of one of its namespaces, in a scope after
///   `trooper@<scope>/`. It never clears the backend as a whole.
/// - **Keys and values** are non-empty strings; [read] returns exactly the
///   last value passed to [write] for that key, or `null`.
///
/// Extend this class; it cannot be implemented, so that every storage has a
/// [clear] that works. The analyzer reports a class with its own [clear] or
/// [scope]. New members can be added in minor releases, with an implementation.
///
/// ### Plain text
/// Trooper writes values as plain-text JSON (a [StorageEnvelope] around the codec
/// output) and keys as readable [QueryKey.storageKey]s. Nothing is encrypted. For
/// sensitive data, extend this class over an encrypted store or wrap an
/// existing backend in a decorator that encrypts values in [write] and decrypts
/// them in [read]; keep keys unencrypted, as [getAllKeys] is matched by prefix.
/// See "Persistence & Sensitive Data" in the README for a complete example.
///
/// ### Example:
/// ```dart
/// final class MySecureStorageBackend extends StorageBackend {
///   @override
///   Future<String?> read(String key) => ...;
///   ...
/// }
/// ```
abstract base class StorageBackend {
  /// Called by the adapter that extends this class.
  const StorageBackend();

  /// Reads the string value associated with [key], or `null` if not found.
  Future<String?> read(String key);

  /// Writes the string [value] for [key], replacing any previous value.
  Future<void> write(String key, String value);

  /// Deletes the entry associated with [key]. Deleting a missing key is not
  /// an error.
  Future<String?> delete(String key);

  /// Returns all currently stored keys.
  ///
  /// Trooper uses this to purge every entry of a namespace (keys starting
  /// with [QueryKey.storagePrefix]) on `invalidate()` and `clear()`,
  /// including entries written in earlier sessions. It must return keys
  /// persisted by any session, not only by the current one. Keys that do not
  /// belong to Trooper are ignored.
  Future<Set<String>> getAllKeys();

  /// A part of this storage that [clear] of this storage leaves alone.
  ///
  /// Use it for data that outlives the user, such as a theme, or name every
  /// lifetime: `storage.scope('session')` and `storage.scope('device')`. A scope
  /// is a storage of its own. It has its own [clear], and the same [name] always
  /// returns the same scope.
  @nonVirtual
  StorageBackend scope(String name) => SharedStorage.of(this).scope(name);

  /// Deletes everything that was persisted in this storage, except for what is
  /// in a [scope] of it. Call it on logout.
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
  @nonVirtual
  Future<void> clear() => SharedStorage.of(this).clear();
}

/// An in-memory implementation of [StorageBackend].
///
/// Backed by a standard Dart [Map], ideal for unit testing, mocks, and
/// environments without disk access.
final class InMemoryStorageBackend extends StorageBackend {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<String?> delete(String key) async => _data.remove(key);

  @override
  Future<Set<String>> getAllKeys() async => Set.unmodifiable(_data.keys);

  /// Synchronous inspection of currently stored entries (useful in tests).
  int get count => _data.length;
}
