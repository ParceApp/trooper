import 'package:flutter_test/flutter_test.dart';
import 'package:trooper/testing.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/controllers.dart';

/// `select` and `and` return real accessors, so blocs and plain Dart code can
/// use them as well.
void main() {
  late FakeAccessor<String, ()> name;
  late FakeAccessor<int, ()> age;

  setUp(() {
    name = FakeAccessor();
    age = FakeAccessor();
    addTearDown(name.close);
    addTearDown(age.close);
  });

  group('select', () {
    test('maps every state', () async {
      final length = name.select((n) => n.length);
      final states = <StatefulData<int>>[];
      final subscription = length.watch().listen(states.add);
      name
        ..emitLoading(progress: 0.5)
        ..emitData('Ann')
        ..emitRefreshing('Ann')
        ..emitError('no', staleData: 'Ann')
        ..emitError('no');
      await pumpEventQueue();
      expect(states, [
        DataInitial<int>(),
        DataLoading<int>(progress: 0.5),
        DataLoaded(3),
        DataRefreshing(3),
        DataError<int>('no', staleData: 3),
        DataError<int>('no'),
      ]);
      expect(length.current(), DataError<int>('no'));
      expect(length.currentData(), isNull);
      await subscription.cancel();
    });

    test('forwards all calls', () async {
      final length = name.select((n) => n.length);
      name.emitData('Ann');
      expect(await length.get(()), 3);
      expect(await length.refresh(()), 3);
      expect(length.currentData(), 3);
      expect(length.stream.currentState, DataLoaded(3));
      length
        ..trigger(())
        ..invalidate();
      expect(name.getCount, 1);
      expect(name.refreshCount, 1);
      expect(name.triggerCount, 1);
      expect(name.invalidateCount, 1);
    });
  });

  group('and', () {
    test('has data once both have, and joins their states', () {
      final both = name.and(age);
      expect(both.current(), isA<DataInitial<(String, int)>>());
      name.emitData('Ann');
      expect(both.current(), isA<DataLoading<(String, int)>>());
      age.emitData(30);
      expect(both.current(), DataLoaded(('Ann', 30)));
      age.emitRefreshing(30);
      expect(both.current(), DataRefreshing(('Ann', 30)));
      age.emitError('no', staleData: 30);
      expect(
        both.current(),
        DataError<(String, int)>('no', staleData: ('Ann', 30)),
      );
      age.emitError('no');
      expect(both.current(), DataError<(String, int)>('no'));
      expect(both.currentData(), isNull);
    });

    test('streams changes of both and closes with them', () async {
      name.emitData('Ann');
      age.emitData(30);
      final both = name.and(age);
      final data = <(String, int)>[];
      var isDone = false;
      both.stream.dataStream.listen(data.add, onDone: () => isDone = true);
      name.emitData('Bob');
      await pumpEventQueue();
      age.emitData(31);
      await pumpEventQueue();
      expect(data, [('Ann', 30), ('Bob', 30), ('Bob', 31)]);
      await name.close();
      await pumpEventQueue();
      expect(isDone, isFalse);
      await age.close();
      await pumpEventQueue();
      expect(isDone, isTrue);
    });

    test('forwards all calls', () async {
      name.emitData('Ann');
      age.emitData(30);
      final both = name.and(age);
      expect(await both.get(()), ('Ann', 30));
      expect(await both.refresh(()), ('Ann', 30));
      both
        ..watch(initialParameter: (), eager: true)
        ..trigger(())
        ..invalidate();
      for (final source in [name, age]) {
        expect(source.getCount, 1);
        expect(source.refreshCount, 1);
        expect(source.watchCount, 1);
        expect(source.triggerCount, 1);
        expect(source.invalidateCount, 1);
      }
    });

    test('fails with the original error, not with a wrapper', () async {
      name.emitData('Ann');
      age.emitError('offline');
      await expectLater(name.and(age).get(()), throwsA('offline'));
      await expectLater(age.and(name).refresh(()), throwsA('offline'));
    });
  });

  group('reload', () {
    test('loads again', () async {
      final api = FakeApi();
      final c = ShopController(api);
      addTearDown(c.dispose);
      await c.feed.reload();
      await c.feed.reload();
      expect(api.requests, ['feed', 'feed']);
    });

    test('completes when loading fails; the state has the error', () async {
      final api = FakeApi()..failure = 'offline';
      final c = ShopController(
        api,
        config: const TrooperConfig(retryPolicy: RetryPolicy.none()),
      );
      addTearDown(c.dispose);
      await c.feed.reload();
      expect(c.feed.current().errorOrNull, 'offline');
    });

    test('completes after dispose', () async {
      final c = ShopController(FakeApi())..feed;
      await c.dispose();
      await c.feed.reload();
    });
  });
}
