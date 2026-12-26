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
      codec: TrooperCodec.string,
      config: TrooperConfig(
        storage: storage,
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
      codec: TrooperCodec.string,
      config: TrooperConfig(
        storage: storage,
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
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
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
