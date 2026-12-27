import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../stress/stress_support.dart';

class _User implements Persistable<_User> {
  const _User(this.id, {this.friend});

  factory _User.fromJson(Map<String, dynamic> json) => _User(
    json['id'] as int,
    friend: switch (json['friend']) {
      final Map<String, dynamic> friend => _User.fromJson(friend),
      _ => null,
    },
  );

  final int id;
  final _User? friend;

  @override
  Map<String, dynamic> toJson() => {'id': id, 'friend': friend};

  @override
  bool operator ==(Object other) =>
      other is _User && other.id == id && other.friend == friend;

  @override
  int get hashCode => Object.hash(id, friend);

  @override
  String toString() => 'User($id, $friend)';
}

/// A union persists as a whole: the sealed base is [Persistable].
sealed class _Auth implements Persistable<_Auth> {
  const _Auth();

  factory _Auth.fromJson(Map<String, dynamic> json) => switch (json['user']) {
    final int id => _LoggedIn(id),
    _ => const _LoggedOut(),
  };
}

final class _LoggedOut extends _Auth {
  const _LoggedOut();

  @override
  Map<String, dynamic> toJson() => {};
}

final class _LoggedIn extends _Auth {
  const _LoggedIn(this.user);
  final int user;

  @override
  Map<String, dynamic> toJson() => {'user': user};
}

enum _Mode { light, dark }

class _Forgetful implements Persistable<_Forgetful> {
  const _Forgetful(this.name, this.note);
  factory _Forgetful.fromJson(Map<String, dynamic> json) =>
      _Forgetful(json['name'] as String, '');
  final String name;
  final String note;
  @override
  Map<String, dynamic> toJson() => {'name': name, 'note': note};
}

void main() {
  late InMemoryStorageBackend storage;

  setUp(() => storage = InMemoryStorageBackend());

  /// Stores [value], restarts and returns what the new trooper restores.
  Future<T> afterRestart<T>(
    T value, {
    required T initialValue,
    required Persistence<T> persist,
  }) async {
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

  group('restores after a restart', () {
    test('a model and its nested models', () async {
      const user = _User(1, friend: _User(2));
      expect(
        await afterRestart(
          user,
          initialValue: const _User(0),
          persist: storage.json(_User.fromJson),
        ),
        user,
      );
    });

    test('lists and maps of models', () async {
      const users = [_User(1), _User(2)];
      expect(
        await afterRestart(
          users,
          initialValue: const <_User>[],
          persist: storage.jsonList(_User.fromJson),
        ),
        users,
      );
      expect(
        await afterRestart(
          const {'a': _User(1)},
          initialValue: const <String, _User>{},
          persist: storage.jsonMap(_User.fromJson),
        ),
        const {'a': _User(1)},
      );
    });

    test('every case of a sealed union', () async {
      Future<_Auth> restored(_Auth value, _Auth initialValue) => afterRestart(
        value,
        initialValue: initialValue,
        persist: storage.json(_Auth.fromJson),
      );

      expect(
        await restored(const _LoggedIn(7), const _LoggedOut()),
        isA<_LoggedIn>().having((auth) => auth.user, 'user', 7),
      );
      expect(
        await restored(const _LoggedOut(), const _LoggedIn(7)),
        isA<_LoggedOut>(),
      );
    });

    test('enums by name', () async {
      expect(
        await afterRestart(
          _Mode.dark,
          initialValue: _Mode.light,
          persist: storage.enumeration(_Mode.values),
        ),
        _Mode.dark,
      );
    });

    test('types from other packages through jsonWith', () async {
      expect(
        await afterRestart(
          Uri.parse('https://dart.dev'),
          initialValue: Uri(),
          persist: storage.jsonWith(
            fromJson: (json) => Uri.parse(json['uri'] as String),
            toJson: (uri) => {'uri': '$uri'},
          ),
        ),
        Uri.parse('https://dart.dev'),
      );
    });

    test('primitives', () async {
      expect(
        await afterRestart(1, initialValue: 0, persist: storage.integer),
        1,
      );
      expect(
        await afterRestart(
          1.5,
          initialValue: 0.0,
          persist: storage.doublePrecision,
        ),
        1.5,
      );
      expect(
        await afterRestart(true, initialValue: false, persist: storage.boolean),
        isTrue,
      );
      expect(
        await afterRestart('a', initialValue: '', persist: storage.string),
        'a',
      );
      final date = DateTime.utc(2026, 12, 27);
      expect(
        await afterRestart(
          date,
          initialValue: DateTime(0),
          persist: storage.dateTime,
        ),
        date,
      );
    });

    test('null, and strings that look like it', () async {
      Future<String?> restored(String? value) => afterRestart<String?>(
        value,
        initialValue: 'initial',
        persist: storage.string,
      );

      for (final value in [null, 'null', '', '\u0000', '\u0000\u0000a']) {
        expect(await restored(value), value);
      }
      expect(
        await afterRestart<_User?>(
          null,
          initialValue: const _User(1),
          persist: storage.json(_User.fromJson),
        ),
        isNull,
      );
    });
  });

  group('debug builds check that a model can be restored', () {
    Matcher throwsCodecException(String text) => throwsA(
      isA<TrooperCodecException>().having(
        (e) => '$e',
        'message',
        contains(text),
      ),
    );

    test('a field that fromJson ignores', () {
      final trooper = LocalTrooper<_Forgetful, ()>(
        namespace: 'state',
        initialValue: const _Forgetful('', ''),
        persist: storage.json(_Forgetful.fromJson),
      );
      addTearDown(trooper.dispose);

      expect(
        () => trooper.set(const _Forgetful('Ada', 'secret'), ()),
        throwsCodecException('Check [note]'),
      );
    });

    test('a fromJson that cannot read its own JSON', () {
      final codec = TrooperCodec.json<DateTime>(
        fromJson: (json) => json['at'] as DateTime,
        toJson: (value) => {'at': value.toIso8601String()},
      );
      expect(
        () => codec.encode(DateTime(2026)),
        throwsCodecException('DateTime.fromJson() cannot read'),
      );
    });

    test('jsonWith may leave out fields on purpose', () async {
      final restored = await afterRestart(
        const _Forgetful('Ada', 'secret'),
        initialValue: const _Forgetful('', ''),
        persist: storage.jsonWith(
          fromJson: _Forgetful.fromJson,
          toJson: (value) => value.toJson(),
        ),
      );
      expect((restored.name, restored.note), ('Ada', ''));
    });

    test('a query keeps its data and reports the mistake', () async {
      final trooper = QueryTrooper<_Forgetful, ()>(
        namespace: 'state',
        fetch: (_) async => const _Forgetful('Ada', 'secret'),
        persist: storage.json(_Forgetful.fromJson),
      );
      addTearDown(trooper.dispose);

      final uncaught = await uncaughtErrorsOf(() => trooper.get(()));
      expect(uncaught.single, isA<TrooperCodecException>());
      expect(trooper.currentData()?.note, 'secret');
      expect(storage.count, 0);
    });
  });

  test('a controller persists every kind of trooper', () async {
    _App start() {
      final app = _App(storage);
      addTearDown(app.dispose);
      return app;
    }

    final app = start();
    await app.user.get(());
    await app.userById[2].get(());
    await app.price.get(());
    await app.priceOf['a'].get(());
    await app.theme.setAsync(_Mode.dark, ());
    await app.draft.setKeyAsync('a', 'Hello', ());
    await pumpEventQueue();

    final restarted = start()..online = false;
    expect(await restarted.user.get(()), const _User(1));
    expect(await restarted.userById[2].get(()), const _User(2));
    expect(await restarted.price.get(()), 1.5);
    expect(await restarted.priceOf['a'].get(()), 2.5);
    expect(await restarted.theme.get(()), _Mode.dark);
    expect(await restarted.draft['a'].get(()), 'Hello');
  });

  test(
    'clearPersisted() also reaches troopers not used since the start',
    () async {
      final yesterday = _App(storage);
      await yesterday.user.get(());
      await yesterday.draft.setKeyAsync('a', 'private', ());
      await pumpEventQueue();
      await yesterday.dispose();
      await storage.write('settings', 'of the app');

      final today = _App(storage);
      addTearDown(today.dispose);
      today.draft.setKey('b', 'still being written', ());
      today.clearAll();
      await storage.clearPersisted();
      await pumpEventQueue();

      expect(await storage.getAllKeys(), {'settings'});
      expect(today.draft.currentKeyData('b'), '');
    },
  );

  test('local state first used after initialize() restores itself', () async {
    final first = _App(storage);
    await first.theme.setAsync(_Mode.dark, ());
    await first.dispose();

    final restarted = _App(storage);
    addTearDown(restarted.dispose);
    await restarted.initialize();
    final shown = <_Mode?>[];
    final subscription = restarted.theme.watch().dataStream.listen(shown.add);
    await pumpEventQueue();
    await subscription.cancel();

    expect(shown, [_Mode.light, _Mode.dark]);
  });

  test('a query without cache stores nothing', () async {
    final query = QueryTrooper<int, ()>(
      namespace: 'n',
      fetch: (_) async => 1,
      persist: storage.integer,
      config: const TrooperConfig.noCache(),
    );
    addTearDown(query.dispose);

    await query.get(());
    await pumpEventQueue();

    expect(storage.count, 0);
  });

  test('a trooper without persist never touches storage', () async {
    final app = _App(storage);
    addTearDown(app.dispose);

    app.selection.set(1, ());
    app.selection.invalidate();
    await pumpEventQueue();

    expect(storage.count, 0);
    expect(app.selection.persist, same(Persistence.none));
  });
}

class _App extends TrooperController {
  _App(this.storage);

  final StorageBackend storage;
  bool online = true;

  T _fetch<T>(T value) => online ? value : throw StateError('offline');

  late final user = query<_User, ()>(
    namespace: 'user',
    fetch: (_) async => _fetch(const _User(1)),
    persist: storage.json(_User.fromJson),
  );
  late final userById = keyedQuery<int, _User, ()>(
    namespace: 'user_by_id',
    fetch: (id, _) async => _fetch(_User(id)),
    persist: storage.json(_User.fromJson),
  );
  late final price = stream<double, ()>(
    namespace: 'price',
    streamFactory: (_, _) => Stream.value(_fetch(1.5)),
    persist: storage.doublePrecision,
  );
  late final priceOf = keyedStream<String, double, ()>(
    namespace: 'price_of',
    streamFactory: (_, _, _) => Stream.value(_fetch(2.5)),
    persist: storage.doublePrecision,
  );
  late final theme = local<_Mode, ()>(
    namespace: 'theme',
    initialValue: _Mode.light,
    persist: storage.enumeration(_Mode.values),
  );
  late final draft = keyedLocal<String, String, ()>(
    namespace: 'draft',
    initialValue: '',
    persist: storage.string,
  );
  late final selection = local<int?, ()>(
    namespace: 'selection',
    initialValue: null,
  );
}
