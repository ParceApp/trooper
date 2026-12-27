// Adversarial tests for the `persist:` API: mistakes that pass the analyzer
// but fail at runtime, mix up data or lose it silently.
@TestOn('vm')
@Timeout(Duration(minutes: 1))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../static/static_checker.dart';
import 'stress_support.dart';

void main() {
  late GatedStorage storage;
  setUp(() => storage = GatedStorage());

  /// Stores [value], restarts the app and returns what is restored.
  Future<T> afterRestart<T>(
    T value,
    T initialValue,
    Persistence<T> persist,
  ) async {
    LocalTrooper<T, ()> start() {
      final trooper = LocalTrooper<T, ()>(
        namespace: 'state',
        initialValue: initialValue,
        persist: persist,
      );
      addTearDown(trooper.dispose);
      return trooper;
    }

    await start().setAsync(value, ());
    return start().get(());
  }

  group('local state is deleted', () {
    test('K-01 a read that fails once does not delete the draft', () async {
      final locked = _LockedStorage()..seed(const QueryKey('draft', ()), 'x');
      final t = LocalTrooper<String, ()>(
        namespace: 'draft',
        initialValue: '',
        persist: locked.string,
      );
      addTearDown(t.dispose);
      await t.get(());
      await settle();
      expect(locked.data, isNotEmpty, reason: 'the only copy was deleted');
    });

    test('K-02 an entry the new app version cannot read is kept', () async {
      storage.seed(const QueryKey('note', ()), '{"text":"three hours"}');
      final t = LocalTrooper<_Note?, ()>(
        namespace: 'note',
        initialValue: null,
        persist: storage.json(_Note.fromJson),
      );
      addTearDown(t.dispose);
      await t.get(());
      await settle();
      expect(storage.data, isNotEmpty, reason: 'a fixed update finds nothing');
    });
  });

  group('compiles, fails at runtime', () {
    test('K-03 fromJson of one case does not persist the union', () async {
      await expectLater(
        afterRestart<_Auth>(
          _LoggedOut(),
          _LoggedOut(),
          storage.json(_LoggedIn.fromJson),
        ),
        throwsA(isA<TrooperCodecException>()),
        reason: 'logged in after logout',
      );
    });

    test(
      'K-04 a codec for a narrower type is a static error',
      () => expectStaticErrors('''
import 'package:trooper/trooper.dart';
final storage = InMemoryStorageBackend();
class User implements Persistable<User> {
  User();
  factory User.fromJson(Map<String, dynamic> json) => User();
  @override
  Map<String, dynamic> toJson() => {};
}
class App extends TrooperController {
  late final a = local(namespace: 'a', initialValue: 0, persist: storage.string); // error: can't
  late final b = local<num, ()>(namespace: 'b', initialValue: 0, persist: storage.integer); // error: can't
  late final c = query<List<User?>, ()>(namespace: 'c', fetch: (_) async => [], persist: storage.jsonList(User.fromJson)); // error: can't
  late final d = query<Iterable<User>, ()>(namespace: 'd', fetch: (_) async => [], persist: storage.jsonList(User.fromJson)); // error: can't
}
void main() {}
'''),
    );

    test('K-05 a list with nullable items is stored', () async {
      final restored = await afterRestart<List<_Note?>>(
        [null, _Note('a')],
        [],
        .to(storage, .list(.model(_Note.fromJson))),
      );
      expect(restored.map((note) => note?.title), [null, 'a']);
    });

    test('K-06 a failing toJson is visible without telemetry', () async {
      final printed = <String>[];
      final errors = await runZoned(
        () => uncaughtErrorsOf(() async {
          final q = QueryTrooper<_Event, ()>(
            namespace: 'event',
            fetch: (_) async => _Event(DateTime(2026)),
            persist: storage.json(_Event.fromJson),
          );
          await q.get(());
          await settle();
          await q.dispose();
        }),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => printed.add(line),
        ),
      );
      expect(storage.data, isEmpty);
      expect([...errors, ...printed], isNotEmpty, reason: 'silently in memory');
    });

    test('K-07 a value that cannot be read back is not accepted', () async {
      Object? result;
      try {
        result = await afterRestart<_Tags>(
          _Tags(['a']),
          _Tags([]),
          storage.json(_Tags.fromJson),
        );
      } on TrooperCodecException catch (error) {
        result = error;
      }
      expect(
        result,
        anyOf(
          isA<TrooperCodecException>(),
          isA<_Tags>().having((t) => t.tags, 'tags', ['a']),
        ),
        reason: 'setAsync() succeeded, the data is gone after the restart',
      );
    });
  });

  group('data of another parameter', () {
    test('K-08 Equatable parameters in a release build', () async {
      Future<String> open(String name) async {
        final q = QueryTrooper<String, (_Filter,)>(
          namespace: 'products',
          fetch: (p) async => 'list of ${p.$1.name}',
          persist: storage.string,
        );
        final result = await q.get((_Filter(name),));
        await settle();
        await q.dispose();
        return result;
      }

      String? shown;
      await uncaughtErrorsOf(() async {
        await open('shoes');
        shown = await open('shirts');
      });
      expect(shown, 'list of shirts');
    });

    test('K-09 unequal parameters never share an entry', () {
      bool share(Record a, Record b) {
        final (first, second) = (QueryKey('q', a), QueryKey('q', b));
        return first.hasStableStorageKey &&
            second.hasStableStorageKey &&
            first.storageKey == second.storageKey;
      }

      expect({
        if (share((tag: null), (tag: 'null'))) 'null and "null"',
        if (share((a: '1, b: 2', b: '3'), (a: '1', b: '2, b: 3')))
          'text with a comma',
        if (share(('1, 2', '3', 0, 0, 0, 0), ('1', '2, 3', 0, 0, 0, 0)))
          'six positional fields',
      }, isEmpty);
    });

    test('K-12 a persisted local value per parameter', () async {
      storage
        ..seed(const QueryKey('note', (1,)), 'note 1')
        ..seed(const QueryKey('note', (2,)), 'note 2');
      final t = LocalTrooper<String, (int,)>(
        namespace: 'note',
        initialValue: '',
        persist: storage.string,
      );
      addTearDown(t.dispose);
      expect([await t.get((1,)), await t.get((2,))], ['note 1', 'note 2']);
    });
  });

  group('time zones', () {
    Future<String> run(String zone, List<String> args) async {
      final result = await Process.run(
        Platform.resolvedExecutable,
        ['test/stress/tz_probe.dart', ...args],
        environment: {'TZ': zone},
      );
      return '${result.stdout}'.trim();
    }

    test('K-10 a DateTime keeps its moment after a flight', () async {
      final stored = await run('Europe/Berlin', ['write']);
      expect(await run('America/New_York', ['read', stored]), '0');
    });

    test('K-11 an expired entry stays expired after a flight', () async {
      final stored = await run('Europe/Berlin', ['writeEntry']);
      expect(await run('America/New_York', ['readEntry', stored]), 'true');
    });
  });

  test('K-14 one write that never ends does not block get()', () async {
    storage.writeGate = Completer<void>();
    final q = QueryTrooper<int, ()>(
      namespace: 'q',
      fetch: (_) async => 1,
      persist: storage.integer,
    );
    await q.get(());
    q.invalidate();
    await mustFinish(q.get(()), 'get() waits for the purge, that for a write');
  });

  test('K-15 setKeyAsync() does not report success without storing', () async {
    final t = KeyedLocalTrooper<_Id, String, ()>(
      namespace: 'draft',
      initialValue: '',
      persist: storage.string,
    );
    addTearDown(t.dispose);
    Object? error;
    try {
      await t.setKeyAsync(_Id(), 'hello', ());
    } catch (e) {
      error = e;
    }
    expect(storage.data.isNotEmpty || error is TrooperStorageException, isTrue);
  });

  test('K-16 a corrupt bool is an error, not false', () {
    expect(
      () => TrooperCodec.boolean.decode('corrupt'),
      throwsA(isA<TrooperCodecException>()),
    );
  });

  test('K-17 nested lists do not grow with every level', () {
    final codec = TrooperCodec.list(
      TrooperCodec.list(TrooperCodec.model(_Note.fromJson)),
    );
    final data = [
      for (var i = 0; i < 100; i++) [for (var j = 0; j < 10; j++) _Note('a')],
    ];
    String entry(String payload) =>
        StorageEnvelope(payload: payload, createdAt: DateTime(2026)).encode();
    expect(
      entry(codec.encode(data)).length,
      lessThan(1.5 * entry(jsonEncode(data)).length),
    );
  });
}

/// Fails to read while the device is locked, like the iOS keychain.
class _LockedStorage extends GatedStorage {
  @override
  Future<String?> read(String key) => Future.error(StateError('locked'));
}

/// The new version requires `title`; entries of the old one lack it.
class _Note implements Persistable<_Note> {
  _Note(this.title);
  factory _Note.fromJson(Map<String, dynamic> json) =>
      _Note(json['title'] as String);
  final String title;
  @override
  Map<String, dynamic> toJson() => {'title': title};
}

class _Event implements Persistable<_Event> {
  _Event(this.date);
  factory _Event.fromJson(Map<String, dynamic> json) =>
      _Event(json['date'] as DateTime);
  final DateTime date;
  @override
  Map<String, dynamic> toJson() => {'date': date};
}

class _Tags implements Persistable<_Tags> {
  _Tags(this.tags);
  factory _Tags.fromJson(Map<String, dynamic> json) =>
      _Tags(json['tags'] as List<String>);
  final List<String> tags;
  @override
  Map<String, dynamic> toJson() => {'tags': tags};
}

sealed class _Auth implements Persistable<_Auth> {}

class _LoggedOut extends _Auth {
  @override
  Map<String, dynamic> toJson() => {};
}

class _LoggedIn extends _Auth {
  _LoggedIn(this.user);
  factory _LoggedIn.fromJson(Map<String, dynamic> json) =>
      _LoggedIn(json['user'] as String? ?? '');
  final String user;
  @override
  Map<String, dynamic> toJson() => {'user': user};
}

/// What `package:equatable` does in release builds: `toString()` returns only
/// the type, unless `stringify` is set.
class _Filter {
  _Filter(this.name);
  final String name;
  @override
  bool operator ==(Object other) => other is _Filter && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => '$runtimeType';
}

class _Id {}
