import 'package:flutter_test/flutter_test.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_bloc/src/sources/watched.dart';
import 'package:trooper_bloc/testing.dart';

void main() {
  final owner = Object();

  group('WatchedHandle', () {
    test('initializes state synchronously from accessor.current()', () {
      final fake = FakeAccessor<String, ()>(initialData: 'hello');
      final handle = WatchedHandle<String>(
        owner: owner,
        accessor: fake,
        open: fake.watch,
        onUpdate: (_) {},
      );

      expect(handle.state, isA<DataLoaded<String>>());
      expect(handle.hasData, isTrue);
      expect(handle.dataOrNull, 'hello');
      expect(handle.isLoading, isFalse);
      expect(handle.isError, isFalse);
    });

    test(
      'updates state and invokes onUpdate callback when stream emits',
      () async {
        final fake = FakeAccessor<String, ()>(initialData: 'v1');
        var updateCalls = 0;
        final handle = WatchedHandle<String>(
          owner: owner,
          accessor: fake,
          open: fake.watch,
          onUpdate: (_) => updateCalls++,
        );
        handle.attach();

        expect(updateCalls, 0);

        fake.emitData('v2');
        await pumpEventQueue();

        expect(handle.dataOrNull, 'v2');
        expect(updateCalls, 1);
      },
    );

    test('a snapshot freezes state while liveState keeps updating', () async {
      final fake = FakeAccessor<String, ()>(initialData: 'initial');
      final handle = WatchedHandle<String>(
        owner: owner,
        accessor: fake,
        open: fake.watch,
        onUpdate: (_) {},
      )..attach();
      final snapshot = SourceSnapshot(
        [handle],
        owner: owner,
        isCurrent: () => true,
      );

      await snapshot.run(() async {
        fake.emitData('update');
        await pumpEventQueue();
        expect(handle.dataOrNull, 'initial');
        expect(handle.liveState.dataOrNull, 'update');

        snapshot.release();
        expect(handle.dataOrNull, 'update');
      });
    });

    test(
      'passively listens to parameterized accessor and receives background updates',
      () async {
        final fake = FakeAccessor<String, ({String language})>();
        var updateCalls = 0;
        final handle = WatchedHandle<String>(
          owner: owner,
          accessor: fake,
          open: fake.watch,
          onUpdate: (_) => updateCalls++,
        );
        handle.attach();

        expect(handle.state, isA<DataInitial<String>>());

        fake.emitData('item-2');
        await pumpEventQueue();
        expect(handle.dataOrNull, 'item-2');
        expect(updateCalls, 1);
      },
    );

    test('resume delivers the update missed while paused', () async {
      final fake = FakeAccessor<int, ()>(initialData: 10);
      var updateCalls = 0;
      final handle = WatchedHandle<int>(
        owner: owner,
        accessor: fake,
        open: fake.watch,
        onUpdate: (_) => updateCalls++,
      );
      handle.attach();

      handle.pause();
      fake.emitData(20);
      await pumpEventQueue();
      // Should not have triggered while paused
      expect(updateCalls, 0);

      handle.resume();
      await pumpEventQueue();
      expect(handle.dataOrNull, 20);
      expect(updateCalls, 1);
    });

    test('disposal cancels subscription and ignores further updates', () async {
      final fake = FakeAccessor<String, ()>(initialData: 'init');
      var updateCalls = 0;
      final handle = WatchedHandle<String>(
        owner: owner,
        accessor: fake,
        open: fake.watch,
        onUpdate: (_) => updateCalls++,
      );
      handle.attach();

      handle.dispose();
      fake.emitData('after-dispose');
      await pumpEventQueue();

      expect(updateCalls, 0);
    });

    test('exposes backing accessor and handles stream errors', () async {
      final fake = FakeAccessor<String, ()>(initialData: 'initial');
      var updateCalls = 0;
      final handle = WatchedHandle<String>(
        owner: owner,
        accessor: fake,
        open: fake.watch,
        onUpdate: (_) => updateCalls++,
      );
      handle.attach();

      expect(identical(handle.accessor, fake), isTrue);

      fake.emitError('network-failure');
      await pumpEventQueue();

      expect(handle.isError, isTrue);
      expect(handle.state, isA<DataError<String>>());
      expect(updateCalls, 1);

      fake.emitStreamError('raw-stream-error');
      await pumpEventQueue();

      expect(handle.isError, isTrue);
      expect((handle.state as DataError<String>).error, 'raw-stream-error');
      expect(updateCalls, 2);

      handle.dispose();
    });
  });
}
