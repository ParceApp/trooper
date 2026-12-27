import 'package:test/test.dart';
import 'package:trooper/testing.dart';
import 'package:trooper/trooper.dart';

void main() {
  group('FakeAccessor', () {
    test('replays the current state and follows changes', () async {
      final fake = FakeAccessor<int, ()>(initialData: 1);
      final states = <int?>[];
      final sub = fake.watch().listen((s) => states.add(s.dataOrNull));
      fake.emitData(2);
      await pumpEventQueue();
      expect(states, [1, 2]);
      expect(fake.watchCount, 1);
      await sub.cancel();
      await fake.close();
    });

    test('reads return the data, also when it is null', () async {
      final fake = FakeAccessor<int?, ({int id})>(
        initialState: const DataLoaded(null),
      );
      expect(await fake.get((id: 1), forceRefresh: true), isNull);
      expect(await fake.refresh((id: 2)), isNull);
      expect(fake.lastParameter, (id: 2));
      expect((fake.getCount, fake.refreshCount), (1, 1));
      await fake.close();
    });

    test('reads fail with the shown error, or say what is missing', () async {
      final fake = FakeAccessor<int, ()>();
      await expectLater(fake.get(()), throwsStateError);
      fake.emitError(const FormatException('broken'));
      await expectLater(fake.get(()), throwsFormatException);
      await fake.close();
    });

    test('throws after close(), like a disposed trooper', () async {
      final fake = FakeAccessor<int, ()>(initialData: 1);
      await fake.close();
      expect(fake.watch, throwsStateError);
      expect(() => fake.trigger(()), throwsStateError);
      await expectLater(fake.get(()), throwsStateError);
      await expectLater(fake.refresh(()), throwsStateError);
      expect(fake.currentData(), 1);
    });
  });

  group('FakeKeyedAccessor', () {
    test('combines its keys', () async {
      final users = FakeKeyedAccessor<int, String, ()>(initialData: {1: 'Ada'});
      final keys = <Set<int>>[];
      final sub = users.watchKeys().listen(keys.add);
      users[2].emitData('Bob');
      await pumpEventQueue();
      expect(keys.last, {1, 2});
      expect(users.currentData(), {1: 'Ada', 2: 'Bob'});
      expect(await users.getAll([1, 2], ()), {1: 'Ada', 2: 'Bob'});
      expect(users[1].getCount, 1);

      users.invalidate();
      expect(users.current(), isA<DataInitial<Map<int, String>>>());
      expect((users.invalidateCount, users[1].invalidateCount), (1, 1));
      await sub.cancel();
      await users.close();
    });

    test('reading a key does not add it', () {
      final users = FakeKeyedAccessor<int, String, ()>();
      expect(users[1].current(), isA<DataInitial<String>>());
      expect(users.count, 0);
    });
  });
}
