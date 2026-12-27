import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../fixtures/mock_storage_backend.dart';

void main() {
  late MockStorageBackend storage;

  setUp(() => storage = MockStorageBackend());

  /// Local state as a fresh app start would create it over the same [storage].
  LocalTrooper<String, ()> theme({Duration? timeToLive}) {
    final trooper = LocalTrooper<String, ()>(
      namespace: 'theme',
      initialValue: 'system',
      persist: storage.string,
      config: TrooperConfig(
        timeToLive: timeToLive ?? const TrooperConfig().timeToLive,
      ),
    );
    addTearDown(trooper.dispose);
    return trooper;
  }

  KeyedLocalTrooper<String, String, ()> drafts({Duration? timeToLive}) {
    final trooper = KeyedLocalTrooper<String, String, ()>(
      namespace: 'drafts',
      initialValue: '',
      persist: storage.string,
      config: TrooperConfig(
        timeToLive: timeToLive ?? const TrooperConfig().timeToLive,
      ),
    );
    addTearDown(trooper.dispose);
    return trooper;
  }

  const ttl = Duration(milliseconds: 10);
  Future<void> outliveTtl() => Future<void>.delayed(ttl * 3);

  group('LocalTrooper', () {
    test('persisted state does not expire with timeToLive', () async {
      await theme(timeToLive: ttl).setAsync('dark', ());
      await outliveTtl();

      expect(await theme(timeToLive: ttl).get(()), 'dark');
    });

    test('an entry stored with an expiry is restored after it', () async {
      final longAgo = DateTime.now().subtract(const Duration(days: 30));
      await storage.write(
        const QueryKey('theme', ()).storageKey,
        StorageEnvelope(
          payload: 'dark',
          createdAt: longAgo,
          expiresAt: longAgo.add(const Duration(minutes: 1)),
        ).encode(),
      );

      expect(await theme().get(()), 'dark');
    });

    test('initialize() restores parameterless state', () async {
      await theme().setAsync('dark', ());

      final restarted = theme();
      await restarted.initialize();

      expect(restarted.currentData(), 'dark');
    });

    test('setAsync writes once', () async {
      await theme().setAsync('dark', ());
      await pumpEventQueue();

      expect(storage.writeCount, 1);
    });

    test('setAsync reports a failed write once', () async {
      storage.failOnWrite = true;
      final telemetry = TelemetryHub.isolated();
      addTearDown(telemetry.dispose);
      final errors = <TrooperEvent>[];
      telemetry.events.listen(errors.add);
      final trooper = LocalTrooper<String, ()>(
        namespace: 'theme',
        initialValue: 'system',
        persist: storage.string,
        telemetry: telemetry,
      );
      addTearDown(trooper.dispose);

      await expectLater(
        trooper.setAsync('dark', ()),
        throwsA(isA<TrooperStorageException>()),
      );
      await pumpEventQueue();

      expect(errors.whereType<PersistenceErrorEvent>(), hasLength(1));
    });

    test('reset deletes the entry without writing the initial value', () async {
      final trooper = theme();
      await trooper.setAsync('dark', ());

      trooper.reset(());
      await pumpEventQueue();
      expect(storage.entries, isEmpty);
      expect((storage.writeCount, storage.deleteCount), (1, 1));

      await trooper.resetAsync(());
      expect((storage.writeCount, storage.deleteCount), (1, 2));
    });
  });

  // Nothing else holds this data, so whatever goes wrong must not delete it.
  group('persisted state survives', () {
    final build = <String, Accessor<String, ()> Function()>{
      'LocalTrooper': () => theme(),
      'KeyedLocalTrooper': () => drafts()['a'],
    };
    final keys = {
      'LocalTrooper': const QueryKey('theme', ()).storageKey,
      'KeyedLocalTrooper': const QueryKey.keyed(
        'drafts',
        key: 'a',
        parameter: (),
      ).storageKey,
    };

    for (final MapEntry(key: name, value: start) in build.entries) {
      final initial = name == 'LocalTrooper' ? 'system' : '';

      test('an entry this app version cannot read ($name)', () async {
        await storage.write(keys[name]!, '{"version":99}');

        expect(await start().get(()), initial);
        await pumpEventQueue();

        expect(storage.entries, hasLength(1));
      });

      test('a failing read ($name)', () async {
        await storage.write(
          keys[name]!,
          StorageEnvelope(payload: 'saved', createdAt: DateTime.now()).encode(),
        );
        storage.failOnRead = true;
        expect(await start().get(()), initial);
        await pumpEventQueue();

        storage.failOnRead = false;
        expect(await start().get(()), 'saved');
      });
    }

    test('dispose() while it is read', () async {
      await theme().setAsync('dark', ());
      await drafts().setKeyAsync('a', 'Hello', ());
      storage.readDelay = ttl;

      final themeTrooper = theme();
      final draftTrooper = drafts();
      final reads = [themeTrooper.get(()), draftTrooper.getKey('a', ())];
      await themeTrooper.dispose();
      await draftTrooper.dispose();
      expect(await reads.wait, ['system', '']);
      await pumpEventQueue();

      expect(storage.entries, hasLength(2));
    });

    test('a storage that hangs', () async {
      await theme().setAsync('dark', ());
      storage.readDelay = const Duration(seconds: 1);
      final trooper = LocalTrooper<String, ()>(
        namespace: 'theme',
        initialValue: 'system',
        persist: storage.string,
        config: const TrooperConfig(timeout: ttl),
      );
      addTearDown(trooper.dispose);

      expect(await trooper.get(()), 'system');
      expect(storage.entries, hasLength(1));
    });
  });

  group('invalidate() shows the initial value and never DataInitial', () {
    test('LocalTrooper', () async {
      final trooper = theme()..set('dark', ());
      final states = <StatefulData<String>>[];
      final subscription = trooper.stream.listen(states.add);
      trooper.invalidate();
      await pumpEventQueue();
      await subscription.cancel();

      expect(states.map((state) => state.dataOrNull), ['dark', 'system']);
      expect(storage.entries, isEmpty);
    });

    test('KeyedLocalTrooper, which forgets keys nobody watches', () async {
      final trooper = drafts()
        ..setKey('watched', 'Hello', ())
        ..setKey('other', 'Hello', ());
      final states = <StatefulData<String>>[];
      final subscription = trooper.watchKey('watched').listen(states.add);
      trooper.invalidate();
      await pumpEventQueue();

      expect(states.map((state) => state.dataOrNull), ['Hello', '']);
      expect(trooper.currentDataMap, {'watched': ''});
      expect(trooper.currentKeyData('other'), '');
      expect(storage.entries, isEmpty);
      await subscription.cancel();
    });
  });

  group('null as a value', () {
    test('LocalTrooper.get and update keep null after set(null)', () async {
      final trooper = LocalTrooper<int?, ()>(
        namespace: 'selected',
        initialValue: 1,
      );
      addTearDown(trooper.dispose);
      trooper.set(null, ());

      expect(await trooper.get(()), isNull);
      expect(trooper.update((current) => current == null ? 7 : -1, ()), 7);
    });

    test('KeyedLocalTrooper keeps null after setKey(null)', () async {
      final trooper = KeyedLocalTrooper<String, int?, ()>(
        namespace: 'selected',
        initialValue: 1,
        config: const TrooperConfig.noCache(),
      );
      addTearDown(trooper.dispose);
      trooper.setKey('a', null, ());

      expect(await trooper.getKey('a', ()), isNull);
      expect(
        trooper.updateKey('a', (current) => current == null ? 7 : -1, ()),
        7,
      );
    });
  });

  group('KeyedLocalTrooper', () {
    test('persisted state does not expire with timeToLive', () async {
      await drafts(timeToLive: ttl).setKeyAsync('a', 'Hello', ());
      await outliveTtl();

      expect(await drafts(timeToLive: ttl).getKey('a', ()), 'Hello');
    });

    test('an eager watchKey restores persisted state', () async {
      await drafts().setKeyAsync('a', 'Hello', ());

      final restarted = drafts();
      restarted.watchKey('a', initialParameter: (), eager: true);
      await pumpEventQueue();

      expect(restarted.currentKeyData('a'), 'Hello');
    });

    test('getKey after watchKey restores persisted state', () async {
      await drafts().setKeyAsync('a', 'Hello', ());

      final restarted = drafts()..watchKey('a', initialParameter: ());

      expect(await restarted.getKey('a', ()), 'Hello');
    });

    test('setKeyAsync writes once', () async {
      await drafts().setKeyAsync('a', 'Hello', ());
      await pumpEventQueue();

      expect(storage.writeCount, 1);
    });

    test(
      'resetKey deletes the entry without writing the initial value',
      () async {
        final trooper = drafts();
        await trooper.setKeyAsync('a', 'Hello', ());

        trooper.resetKey('a', ());
        await pumpEventQueue();
        expect(storage.entries, isEmpty);
        expect((storage.writeCount, storage.deleteCount), (1, 1));

        await trooper.resetKeyAsync('a', ());
        expect((storage.writeCount, storage.deleteCount), (1, 2));
      },
    );
  });
}
