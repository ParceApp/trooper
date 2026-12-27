import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../stress/stress_support.dart';

/// A local trooper has one value per parameter and shows that of the last used
/// one.
void main() {
  late GatedStorage storage;
  setUp(() => storage = GatedStorage());

  group('LocalTrooper', () {
    LocalTrooper<String, (int,)> notes({bool isPersisted = true}) {
      final trooper = LocalTrooper<String, (int,)>(
        namespace: 'note',
        initialValue: '',
        persist: isPersisted ? storage.string : .none,
      );
      addTearDown(trooper.dispose);
      return trooper;
    }

    for (final isPersisted in [true, false]) {
      test('keeps the values apart (persisted: $isPersisted)', () async {
        final trooper = notes(isPersisted: isPersisted)
          ..set('one', (1,))
          ..update((note) => '${note}two', (2,));

        expect(trooper.currentData(), 'two');
        expect(await trooper.get((1,)), 'one');
        expect(trooper.currentData(), 'one');
        expect(await trooper.get((3,)), '');
        expect(trooper.currentData(), '');
        expect(trooper.reset((2,)), '');
        expect(await trooper.get((1,)), 'one');
      });
    }

    test('reads running at the same time do not mix', () async {
      storage
        ..seed(const QueryKey('note', (1,)), 'one')
        ..seed(const QueryKey('note', (2,)), 'two')
        ..readGate = Completer<void>();
      final trooper = notes();
      final shown = <String?>[];
      final subscription = trooper.stream.listen(
        (state) => shown.add(state.dataOrNull),
      );

      final reads = Future.wait([trooper.get((1,)), trooper.get((2,))]);
      storage.readGate!.complete();

      expect(await reads, ['one', 'two']);
      await settle();
      await subscription.cancel();
      expect(trooper.currentData(), 'two');
      expect(shown, isNot(contains('one')), reason: 'not the last used one');
    });

    test('an eager watch switches to its parameter', () async {
      storage.seed(const QueryKey('note', (2,)), 'two');
      final trooper = notes()..set('one', (1,));

      trooper.watch(initialParameter: (2,), eager: true);
      expect(trooper.currentData(), '', reason: 'never the value of (1,)');
      await settle();
      expect(trooper.currentData(), 'two');
      expect(trooper.isHydrated, isTrue);
    });

    test('invalidate() forgets the values of every parameter', () async {
      final trooper = notes()
        ..set('one', (1,))
        ..set('two', (2,))
        ..invalidate();

      expect(await trooper.get((1,)), '');
      expect(await trooper.get((2,)), '');
      await settle();
      expect(storage.data, isEmpty);
    });
  });

  group('KeyedLocalTrooper', () {
    KeyedLocalTrooper<String, String, (int,)> notes() {
      final trooper = KeyedLocalTrooper<String, String, (int,)>(
        namespace: 'note',
        initialValue: '',
        persist: storage.string,
      );
      addTearDown(trooper.dispose);
      return trooper;
    }

    test('keeps the values of a key apart', () async {
      final trooper = notes()
        ..setKey('a', 'one', (1,))
        ..updateKey('a', (note) => '${note}two', (2,));

      expect(trooper.currentKeyData('a'), 'two');
      expect(await trooper.getKey('a', (1,)), 'one');
      expect(trooper.currentKeyData('a'), 'one');
      expect(await trooper.getKey('a', (3,)), '');
      expect(trooper.currentKeyData('a'), '');
    });

    test('restores the value of each parameter', () async {
      await notes().setKeyAsync('a', 'one', (1,));
      await notes().setKeyAsync('a', 'two', (2,));

      final trooper = notes();
      expect(
        await Future.wait([
          trooper.getKey('a', (1,)),
          trooper.getKey('a', (2,)),
        ]),
        ['one', 'two'],
      );
      expect(trooper.currentKeyData('a'), 'two');
      expect(trooper.isHydratedKey('a'), isTrue);
      expect(trooper.isHydratedKey('b'), isFalse);
    });

    test('invalidateKey() forgets the values of every parameter', () async {
      final trooper = notes()
        ..setKey('a', 'one', (1,))
        ..setKey('a', 'two', (2,))
        ..setKey('b', 'one', (1,))
        ..invalidateKeys(['a']);

      expect(await trooper.getKey('a', (1,)), '');
      expect(await trooper.getKey('a', (2,)), '');
      expect(await trooper.getKey('b', (1,)), 'one');
    });
  });
}
