@TestOn('vm')
@Timeout(Duration(minutes: 2))
library;

import 'package:test/test.dart';

import 'static_checker.dart';

/// Models and a backend shared by the snippets.
const _prelude = '''
import 'package:trooper/trooper.dart';

final storage = InMemoryStorageBackend();
StorageBackend? noStorage;

class User implements Persistable<User> {
  User(this.id);
  factory User.fromJson(Map<String, dynamic> json) => User(json['id'] as int);
  final int id;
  @override
  Map<String, dynamic> toJson() => {'id': id};
}

/// Has both members, but does not say that it can be persisted.
class Plain {
  Plain();
  factory Plain.fromJson(Map<String, dynamic> json) => Plain();
  Map<String, dynamic> toJson() => {};
}

/// Does not name itself.
class Raw implements Persistable {
  Raw();
  factory Raw.fromJson(Map<String, dynamic> json) => Raw();
  @override
  Map<String, dynamic> toJson() => {};
}

class NoFromJson implements Persistable<NoFromJson> {
  @override
  Map<String, dynamic> toJson() => {};
}

/// Only one case of the union can be persisted.
sealed class Auth {}
class LoggedOut extends Auth {}
class LoggedIn extends Auth implements Persistable<LoggedIn> {
  LoggedIn();
  factory LoggedIn.fromJson(Map<String, dynamic> json) => LoggedIn();
  @override
  Map<String, dynamic> toJson() => {};
}

enum Mode { light, dark }

LocalTrooper<T> state<T>(T initialValue, {Persistence<T> persist = Persistence.none}) =>
    LocalTrooper(namespace: 'n', initialValue: initialValue, persist: persist);
''';

void main() {
  test(
    'complete persistence compiles',
    () => expectStaticErrors('''
$_prelude
class App extends TrooperController {
  late final a = query<User, ()>(namespace: 'a', fetch: (_) async => User(1), persist: storage.json(User.fromJson));
  late final b = keyedQuery<int, List<User>, ()>(namespace: 'b', fetch: (_, _) async => [], persist: storage.jsonList(User.fromJson));
  late final c = local<Map<String, User>>(namespace: 'c', initialValue: {}, persist: storage.jsonMap(User.fromJson));
  late final d = local<User?>(namespace: 'd', initialValue: null, persist: storage.json(User.fromJson));
  late final e = local<Mode>(namespace: 'e', initialValue: .light, persist: storage.enumeration(Mode.values));
  late final f = local<int?>(namespace: 'f', initialValue: null, persist: storage.integer);
  late final g = stream<String, ()>(namespace: 'g', streamFactory: (_, _) => Stream.value(''), persist: storage.string);
  late final h = keyedStream<int, bool, ()>(namespace: 'h', streamFactory: (_, _, _) => Stream.value(true), persist: storage.boolean);
  late final i = local<Uri>(namespace: 'i', initialValue: Uri(), persist: storage.jsonWith(fromJson: (json) => Uri.parse(json['uri'] as String), toJson: (uri) => {'uri': '\$uri'}));
  late final j = local<Map<String, List<User>>>(namespace: 'j', initialValue: {}, persist: .to(storage, .map(keyCodec: .string, valueCodec: .list(.model(User.fromJson)))));
  late final k = local<int>(namespace: 'k', initialValue: 0, persist: .none);
  late final l = local<int>(namespace: 'l', initialValue: 0);
  late final m = local<List<int?>>(namespace: 'm', initialValue: [], persist: .to(storage, .list(.integer)));
  late final n = local<int>(namespace: 'n', initialValue: 0, persist: 1 > 2 ? .none : storage.integer);
  Persistence<User> get users => storage.json(User.fromJson);
  late final o = local<User>(namespace: 'o', initialValue: User(1), persist: users);
  late final p = local(namespace: 'p', initialValue: User(1), persist: users);
}
void main() {}
'''),
  );

  test(
    'a model that cannot be persisted is an error',
    () => expectStaticErrors('''
$_prelude
class NoToJson implements Persistable<NoToJson> {} // error: Missing concrete implementation of 'PersistableModel.toJson'
final a = state<Plain>(Plain(), persist: storage.json(Plain.fromJson)); // error: 'Persistable<Plain> Function(
final b = state(NoFromJson(), persist: storage.json(NoFromJson.fromJson)); // error: 'fromJson' isn't defined for the type 'NoFromJson'
final c = state<Auth>(LoggedOut(), persist: storage.json(LoggedIn.fromJson)); // error: 'Persistable<Auth> Function(
final d = state<Raw>(Raw(), persist: storage.json(Raw.fromJson)); // error: 'Persistable<Raw> Function(
void main() {}
'''),
  );

  test(
    'a forgotten or wrong argument is an error',
    () => expectStaticErrors('''
$_prelude
final a = state(User(1), persist: storage.json()); // error: 1 positional argument expected
final b = state(User(1), persist: storage); // error: can't be assigned to the parameter type 'Persistence<User>'
final c = state<User>(User(1), persist: storage.string); // error: 'StoredAs<String>' can't be assigned to the parameter type 'Persistence<User>'
final d = state<List<User>>([], persist: storage.json(User.fromJson)); // error: 'Persistable<List<User>> Function(
final e = state(User(1), persist: storage.jsonWith(fromJson: User.fromJson)); // error: 'toJson' is required
void main() {}
'''),
  );

  test(
    'a missing storage is an error',
    () => expectStaticErrors('''
$_prelude
final a = state(User(1), persist: noStorage.json(User.fromJson)); // error: can be 'null'
final b = state(User(1), persist: noStorage?.json(User.fromJson)); // error: 'StoredAs<User>?' can't be assigned
final c = state(User(1), persist: .to(.model(User.fromJson))); // error: 2 positional arguments expected
void main() {}
'''),
  );

  test(
    'a storage with its own clear() is reported',
    () => expectStaticErrors('''
import 'package:trooper/trooper.dart';

abstract base class Adapter extends StorageBackend {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<String?> delete(String key) async => null;
  @override
  Future<Set<String>> getAllKeys() async => {};
}
final class Complete extends Adapter {}
final class Own extends Adapter {
  Future<void> clear() async {} // warning: 'clear' is declared non-virtual in 'StorageBackend'
}
final class LikeHive extends Adapter {
  Future<int> clear() async => 0; // warning: 'clear' is declared non-virtual in 'StorageBackend'
}
final class Interface implements StorageBackend { // error: can't be implemented outside of its library
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
void main() {}
'''),
  );
}
