/// A model that a trooper can persist.
///
/// Implement it on the model itself and name the model as [T]. Add a `fromJson`
/// constructor as well; pass that to [PersistIn.json]:
///
/// ```dart
/// class User implements Persistable<User> {
///   const User({required this.id, required this.name});
///
///   factory User.fromJson(Map<String, dynamic> json) =>
///       User(id: json['id'] as int, name: json['name'] as String);
///
///   final int id;
///   final String name;
///
///   @override
///   Map<String, dynamic> toJson() => {'id': id, 'name': name};
/// }
///
/// late final profile = query<User, ()>(
///   namespace: 'profile',
///   fetch: (_) => api.getProfile(),
///   persist: storage.json(User.fromJson),
/// );
/// ```
///
/// Everything that is missing is an error in the editor: `toJson` on the class,
/// `fromJson` and `implements Persistable<User>` where the trooper is declared.
///
/// With json_serializable or freezed, add only `implements Persistable<User>`;
/// both generate the two members. A sealed class implements it on its base type,
/// so that every case can be persisted. For a type that cannot implement it, such
/// as a generic one or one from another package, use [PersistIn.jsonWith].
typedef Persistable<T> = PersistableModel<T Function(T)>;

/// The interface behind [Persistable]. Implement [Persistable] instead.
///
/// [F] is a function type, so that only a `Persistable<T>` for exactly the type
/// of the trooper is accepted. Otherwise `LoggedIn.fromJson` would persist a
/// trooper of `Auth`, and storing `LoggedOut` would fail at runtime.
abstract interface class PersistableModel<F extends Function> {
  /// Returns this object as JSON: maps with string keys, lists, strings,
  /// numbers, booleans, `null` and other objects with a `toJson()`.
  Map<String, dynamic> toJson();
}
