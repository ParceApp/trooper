import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

void main() {
  late List<String> loaded;
  late QueryTrooper<String, ({String text})> search;

  setUp(() {
    loaded = [];
    search = QueryTrooper(
      namespace: 'search',
      fetch: (p) async {
        loaded.add(p.text);
        return 'found ${p.text}';
      },
    );
  });

  tearDown(() => search.dispose());

  test('at() passes the parameter on every read', () async {
    final dogs = search.withParams((text: 'dogs'));
    expect(await dogs.get(()), 'found dogs');
    expect(await dogs.refresh(()), 'found dogs');
    dogs.trigger((), forceRefresh: true);
    await pumpEventQueue();
    expect(loaded, ['dogs', 'dogs', 'dogs']);
    expect(dogs.currentData(), 'found dogs');
    expect(dogs.current(), same(search.current()));
  });

  test('watch() loads only when it is eager and has a parameter', () async {
    final dogs = search.withParams((text: 'dogs'));
    final passive = dogs.watch().listen((_) {});
    await pumpEventQueue();
    expect(loaded, isEmpty);
    final eager = dogs.watch(initialParameter: (), eager: true).listen((_) {});
    await pumpEventQueue();
    expect(loaded, ['dogs']);
    await passive.cancel();
    await eager.cancel();
  });

  test('invalidate() reaches the resource', () async {
    final dogs = search.withParams((text: 'dogs'));
    await dogs.get(());
    dogs.invalidate();
    expect(search.current(), isA<DataInitial<String>>());
  });

  test('equal resource and parameter make equal accessors', () {
    final dogs = search.withParams((text: 'dogs'));
    expect(search.withParams((text: 'dogs')), dogs);
    expect(search.withParams((text: 'dogs')).hashCode, dogs.hashCode);
    expect(search.withParams((text: 'cats')), isNot(dogs));

    final users = KeyedQueryTrooper<int, String, ({bool full})>(
      namespace: 'users',
      fetch: (id, _) async => '$id',
    );
    addTearDown(users.dispose);
    expect(
      users[1].withParams((full: true)),
      users[1].withParams((full: true)),
    );
    expect(
      users[1].withParams((full: true)),
      isNot(users[2].withParams((full: true))),
    );
  });

  test('at(()) returns a parameterless accessor unchanged', () {
    final dogs = search.withParams((text: 'dogs'));
    expect(dogs.withParams(()), same(dogs));
  });
}
