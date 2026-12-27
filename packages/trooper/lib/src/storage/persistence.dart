import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/persistable.dart';
import 'package:trooper/src/storage/storage_backend.dart';

/// Where and how a trooper of type [T] persists its data.
///
/// Neither exists without the other, so persistence cannot be set up halfway.
/// Created from the storage (see [PersistIn]):
///
/// ```dart
/// persist: storage.json(User.fromJson)       // User implements Persistable
/// persist: storage.jsonList(User.fromJson)   // List<User>
/// persist: storage.enumeration(ThemeMode.values)
/// persist: storage.string
/// ```
///
/// For any other type, combine a [TrooperCodec] with the storage:
///
/// ```dart
/// persist: .to(storage, .list(.integer))
/// ```
///
/// It accepts [StoredAs] for exactly [T], also if [T] is nullable. Anything else
/// is an error in the editor and at compile time.
typedef Persistence<T> = PersistenceOf<T? Function(T)>;

/// A [Persistence] that stores values of type [T].
typedef StoredAs<T> = PersistenceOf<T Function(T?)>;

/// The class behind [Persistence] and [StoredAs]. Use those instead.
///
/// [F] is a function type, so that the types must match exactly. Otherwise
/// `storage.string` would persist a trooper of `Object`, and storing an `int`
/// would fail at runtime.
final class PersistenceOf<F extends Function> {
  const PersistenceOf._(this.storage, this.codec);

  /// Keeps the data in memory only. The default of every trooper.
  ///
  /// Use it to decide at runtime: `persist: isWeb ? .none : storage.string`.
  static const PersistenceOf<Never Function(Object?)> none = PersistenceOf._(
    null,
    null,
  );

  /// Persists in [storage], converting the data with [codec].
  static StoredAs<T> to<T>(StorageBackend storage, TrooperCodec<T> codec) =>
      PersistenceOf._(storage, codec);

  /// The backend that holds the entries, or `null` for [none].
  @internal
  final StorageBackend? storage;

  /// Converts the data to and from a string, or `null` for [none].
  @internal
  final TrooperCodec<Object?>? codec;

  /// The codec for a trooper of type [S], which also stores `null` if [S] is
  /// nullable.
  @internal
  TrooperCodec<S>? codecFor<S>() => (codec as TrooperCodec<S>?)?.orNull<S>();
}

/// Creates the `persist:` argument of a trooper from any [StorageBackend].
extension PersistIn on StorageBackend {
  /// Persists a model that implements [Persistable].
  ///
  /// If the editor reports that `User Function(...)` can't be assigned to
  /// `Persistable<User> Function(...)`, the class lacks
  /// `implements Persistable<User>`.
  StoredAs<T> json<T extends Object>(
    Persistable<T> Function(Map<String, dynamic> json) fromJson,
  ) => .to(this, .model(fromJson));

  /// Persists a list of models that implement [Persistable].
  StoredAs<List<T>> jsonList<T extends Object>(
    Persistable<T> Function(Map<String, dynamic> json) fromJson,
  ) => .to(this, .list(.model(fromJson)));

  /// Persists models that implement [Persistable], by a string key.
  StoredAs<Map<String, T>> jsonMap<T extends Object>(
    Persistable<T> Function(Map<String, dynamic> json) fromJson,
  ) => .to(this, .map(keyCodec: .string, valueCodec: .model(fromJson)));

  /// Persists a type that cannot implement [Persistable], such as a generic one
  /// or one from another package.
  ///
  /// ```dart
  /// persist: storage.jsonWith(
  ///   fromJson: (json) => Page.fromJson(json, User.fromJson),
  ///   toJson: (page) => page.toJson(),
  /// )
  /// ```
  StoredAs<T> jsonWith<T extends Object>({
    required T Function(Map<String, dynamic> json) fromJson,
    required Map<String, dynamic> Function(T value) toJson,
  }) => .to(this, .json(fromJson: fromJson, toJson: toJson));

  /// Persists an enum by the name of its value.
  ///
  /// ```dart
  /// persist: storage.enumeration(ThemeMode.values)
  /// ```
  StoredAs<T> enumeration<T extends Enum>(List<T> values) =>
      .to(this, .enumeration(values));

  /// Persists a [String].
  StoredAs<String> get string => .to(this, .string);

  /// Persists an [int].
  StoredAs<int> get integer => .to(this, .integer);

  /// Persists a [double].
  StoredAs<double> get doublePrecision => .to(this, .doublePrecision);

  /// Persists a [bool].
  StoredAs<bool> get boolean => .to(this, .boolean);

  /// Persists a [DateTime].
  StoredAs<DateTime> get dateTime => .to(this, .dateTime);

  /// Deletes everything that Trooper persisted in this storage, for example on
  /// logout. Other data in the storage stays.
  ///
  /// `TrooperController.clearAll()` only knows the troopers that were used since
  /// the app started. This also deletes what the others persisted earlier. Call
  /// both, the controllers first: that also drops the data in memory. Throws if
  /// the storage fails, because private data may then still be there.
  ///
  /// ```dart
  /// controller.clearAll();
  /// await storage.clearPersisted();
  /// ```
  Future<void> clearPersisted() async {
    final keys = await getAllKeys();
    await Future.wait([
      for (final key in keys)
        if (key.startsWith(QueryKey.storageRoot)) delete(key),
    ]);
  }
}
