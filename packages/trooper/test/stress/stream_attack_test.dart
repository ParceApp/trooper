// Adversarial tests for StreamTrooper and KeyedStreamTrooper.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  group('StreamTrooper', () {
    test('S-01 get(b) never returns the data of a', () async {
      final sources = <int, StreamController<String>>{
        1: StreamController.broadcast(),
        2: StreamController.broadcast(),
      };
      final t = StreamTrooper<String, ({int id})>(
        namespace: 'ticker',
        streamFactory: (p, _) => sources[p.id]!.stream,
        keepAlive: true,
      );
      await t.connect((id: 1));
      sources[1]!.add('price-1');
      await settle();
      final second = t.get((id: 2));
      await settle();
      sources[2]!.add('price-2');
      final value = await second;
      await t.dispose();
      expect(value, 'price-2');
    });

    test('S-02 get() after an error tries again', () async {
      var attempts = 0;
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) {
          attempts++;
          return attempts == 1
              ? Stream<int>.error(StateError('offline'))
              : Stream.value(7);
        },
      );
      await t.get(()).then<void>((_) {}, onError: (_) {});
      final value = await mustFinish(
        t.get(()).then<Object>((v) => v, onError: (Object e) => e),
        'second get()',
      );
      await t.dispose();
      expect(value, 7);
    });

    test('S-03 get() ends when the source closes without data', () async {
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) => const Stream<int>.empty(),
      );
      final get = t.get(()).then<void>((_) {}, onError: (_) {});
      Object? failure;
      try {
        await mustFinish(get, 'get() on an empty source');
      } on TestFailure catch (e) {
        failure = e;
      }
      await t.dispose();
      expect(failure, isNull);
    });

    test('S-04 an async transform keeps the order of events', () async {
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) => Stream.fromIterable([1, 2]),
        keepAlive: true,
        sideEffects: TrooperSideEffects(
          transformRequestResult: (v, _) async {
            await Future<void>.delayed(Duration(milliseconds: v == 1 ? 20 : 1));
            return v;
          },
        ),
      );
      await t.connect(());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final last = t.currentData();
      await t.dispose();
      expect(last, 2);
    });

    test('S-05 a throwing transform becomes a DataError', () async {
      late StatefulData<int> state;
      final errors = await uncaughtErrorsOf(() async {
        final t = StreamTrooper<int, ()>(
          namespace: 'ticker',
          streamFactory: (_, _) => Stream.value(1),
          keepAlive: true,
          sideEffects: TrooperSideEffects(
            transformRequestResult: (_, _) => throw const FormatException(),
          ),
        );
        await t.connect(());
        await settle();
        state = t.current();
        await t.dispose();
      });
      expect(errors, isEmpty);
      expect(state, isA<DataError<int>>());
    });

    test('S-06 dispose during a transform reports no error', () async {
      final errors = await uncaughtErrorsOf(() async {
        final gate = Completer<void>();
        final t = StreamTrooper<int, ()>(
          namespace: 'ticker',
          streamFactory: (_, _) => Stream.value(1),
          keepAlive: true,
          sideEffects: TrooperSideEffects(
            transformRequestResult: (v, _) async {
              await gate.future;
              return v;
            },
          ),
        );
        await t.connect(());
        await settle();
        await t.dispose();
        gate.complete();
        await settle();
      });
      expect(errors, isEmpty);
    });

    test('S-07 re-watching during an L2 read connects again', () async {
      final storage = GatedStorage()..readGate = Completer<void>();
      final source = StreamController<int>.broadcast();
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) => source.stream,
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
      );
      // Open a screen, leave it before storage answered, open it again.
      await t.watch(initialParameter: ()).listen((_) {}).cancel();
      storage.readGate!.complete();
      await settle();
      final seen = <int>[];
      final sub = t.watch(initialParameter: ()).dataStream.listen(seen.add);
      await settle();
      source.add(5);
      await settle();
      await sub.cancel();
      await t.dispose();
      expect(seen, [5]);
    });

    test('S-08 a connection dropped during an L2 read is not opened', () async {
      final storage = GatedStorage()..readGate = Completer<void>();
      var opened = 0;
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) {
          opened++;
          return const Stream<int>.empty();
        },
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
      );
      t.connect(()).ignore();
      await settle();
      await t.disconnect();
      storage.readGate!.complete();
      await settle();
      await t.dispose();
      expect(opened, 0, reason: 'a socket is opened and never closed');
    });

    test('S-09 a failing onRefresh leaves no uncaught error', () async {
      final errors = await uncaughtErrorsOf(() async {
        final source = StreamController<int>.broadcast();
        final t = StreamTrooper<int, ()>(
          namespace: 'ticker',
          streamFactory: (_, _) => source.stream,
          onRefresh: (_) => throw StateError('socket closed'),
        );
        await t.refresh(()).then<void>((_) {}, onError: (_) {});
        await t.dispose();
      });
      expect(errors, isEmpty);
    });

    test('S-10 a throwing onDisconnect still closes the source', () async {
      final source = StreamController<int>();
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) => source.stream,
        onDisconnect: () => throw StateError('socket closed'),
      );
      await t.connect(());
      await t.disconnect().then<void>((_) {}, onError: (_) {});
      final open = source.hasListener;
      expect(open, isFalse, reason: 'the upstream subscription leaks');
    });

    test(
      'S-11 dispose ends although the source never finishes cancel',
      () async {
        final t = StreamTrooper<int, ()>(
          namespace: 'ticker',
          // A generator that waits for a frame cannot react to cancel().
          streamFactory: (_, _) async* {
            await Completer<void>().future;
            yield 1;
          },
          keepAlive: true,
        );
        await t.connect(());
        await mustFinish(t.dispose(), 'dispose() waits for the generator');
      },
    );

    test('S-12 didChangeDependencies reconnects a watched stream', () async {
      var connections = 0;
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) {
          connections++;
          return StreamController<int>.broadcast().stream;
        },
      );
      final sub = t.watch(initialParameter: ()).listen((_) {});
      await settle();
      await t.didChangeDependencies();
      await settle();
      await sub.cancel();
      await t.dispose();
      expect(connections, 2);
    });

    test('S-13 an error for b does not carry data of a', () async {
      final t = StreamTrooper<String, ({int id})>(
        namespace: 'ticker',
        streamFactory: (p, _) => p.id == 1
            ? Stream.value('price-1')
            : Stream.error(StateError('offline')),
        keepAlive: true,
      );
      await t.connect((id: 1));
      await settle();
      await t.connect((id: 2));
      await settle();
      final state = t.current();
      await t.dispose();
      expect((state as DataError<String>).staleData, isNull);
    });

    for (final (policy, expected) in [
      (StalePolicy.keepStaleWhileRevalidate, 1),
      (StalePolicy.discardStaleOnRefresh, null),
    ]) {
      test('S-13b a failed reconnect follows ${policy.name}', () async {
        var opened = 0;
        final source = StreamController<int>();
        final t = StreamTrooper<int, ()>(
          namespace: 'ticker',
          config: TrooperConfig(stalePolicy: policy),
          streamFactory: (_, _) => ++opened == 1
              ? source.stream
              : Stream.error(StateError('offline')),
          keepAlive: true,
        );
        await t.connect(());
        source.add(1);
        await settle();
        await t.disconnect();
        await t.connect(());
        await settle();
        final state = t.current();
        await t.dispose();
        await source.close();
        expect((state as DataError<int>).staleData, expected);
      });
    }

    test('S-13c an error on an open connection keeps the live data', () async {
      final source = StreamController<int>();
      final t = StreamTrooper<int, ()>(
        namespace: 'ticker',
        config: const TrooperConfig(
          stalePolicy: StalePolicy.discardStaleOnRefresh,
        ),
        streamFactory: (_, _) => source.stream,
        keepAlive: true,
      );
      await t.connect(());
      source.add(1);
      await settle();
      source
        ..addError(StateError('hiccup'))
        ..addError(StateError('hiccup'));
      await settle();
      final state = t.current();
      await t.dispose();
      await source.close();
      expect((state as DataError<int>).staleData, 1);
    });
  });

  group('KeyedStreamTrooper', () {
    test('S-14 getKey with a new parameter reconnects', () async {
      final sources = <int, StreamController<String>>{
        1: StreamController.broadcast(),
        2: StreamController.broadcast(),
      };
      final t = KeyedStreamTrooper<String, String, ({int page})>(
        namespace: 'room',
        streamFactory: (_, p, _) => sources[p.page]!.stream,
        keepAlive: true,
      );
      await t.connectKey('a', (page: 1));
      sources[1]!.add('page-1');
      await settle();
      final second = t.getKey('a', (page: 2));
      await settle();
      sources[2]!.add('page-2');
      final value = await second;
      await t.dispose();
      expect(value, 'page-2');
    });

    test('S-15 clear stops a key that is still connecting', () async {
      final gate = Completer<Stream<int>>();
      final source = StreamController<int>.broadcast();
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'room',
        streamFactory: (_, _, _) => gate.future,
        keepAlive: true,
      );
      t.connectKey(1, ()).ignore();
      await settle();
      await t.clear();
      gate.complete(source.stream);
      await settle();
      final (keys, open) = (t.activeKeys, source.hasListener);
      await t.dispose();
      expect(open, isFalse);
      expect(keys, isEmpty);
    });

    test('S-16 pause stops a key that is still connecting', () async {
      final gate = Completer<Stream<int>>();
      final source = StreamController<int>.broadcast();
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'room',
        streamFactory: (_, _, _) => gate.future,
        keepAlive: true,
      );
      t.connectKey(1, ()).ignore();
      await settle();
      t.pause();
      gate.complete(source.stream);
      await settle();
      final open = source.hasListener;
      await t.dispose();
      expect(open, isFalse, reason: 'socket runs in the background');
    });

    test('S-17 dispose calls onDisconnect for open keys', () async {
      final disconnected = <int>[];
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'room',
        streamFactory: (_, _, _) => StreamController<int>.broadcast().stream,
        onDisconnect: disconnected.add,
        keepAlive: true,
      );
      await t.connectKeys([1, 2], ());
      await t.dispose();
      expect(disconnected, unorderedEquals([1, 2]));
    });

    test('S-18 getKey() ends when the source closes without data', () async {
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'room',
        streamFactory: (_, _, _) => const Stream<int>.empty(),
      );
      final get = t.getKey(1, ()).then<void>((_) {}, onError: (_) {});
      Object? failure;
      try {
        await mustFinish(get, 'getKey() on an empty source');
      } on TestFailure catch (e) {
        failure = e;
      }
      await t.dispose();
      expect(failure, isNull);
    });
  });
}
