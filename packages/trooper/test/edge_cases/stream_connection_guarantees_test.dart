import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

typedef _Room = ({int room});

/// One stream trooper, single or keyed, behind the same handles.
typedef _Subject = ({
  Accessor<int, _Room> accessor,
  Future<void> Function(_Room param) connect,
  Future<void> Function() disconnect,
  bool Function() isConnected,
  LifecycleAware trooper,
});

typedef _Build =
    _Subject Function(
      FutureOr<Stream<int>> Function(_Room param) source, {
      TrooperConfig config,
      FutureOr<void> Function()? onDisconnect,
      FutureOr<int> Function(int)? transform,
    });

_Subject _single(
  FutureOr<Stream<int>> Function(_Room param) source, {
  TrooperConfig config = const TrooperConfig(),
  FutureOr<void> Function()? onDisconnect,
  FutureOr<int> Function(int)? transform,
}) {
  final t = StreamTrooper<int, _Room>(
    namespace: 'sg_s',
    codec: TrooperCodec.integer,
    config: config,
    streamFactory: (p, _) => source(p),
    onDisconnect: onDisconnect,
    sideEffects: transform == null
        ? null
        : TrooperSideEffects(transformRequestResult: (d, _) => transform(d)),
  );
  return (
    accessor: t,
    connect: t.connect,
    disconnect: t.disconnect,
    isConnected: () => t.isConnected,
    trooper: t,
  );
}

_Subject _keyed(
  FutureOr<Stream<int>> Function(_Room param) source, {
  TrooperConfig config = const TrooperConfig(),
  FutureOr<void> Function()? onDisconnect,
  FutureOr<int> Function(int)? transform,
}) {
  final t = KeyedStreamTrooper<String, int, _Room>(
    namespace: 'sg_ks',
    codec: TrooperCodec.integer,
    config: config,
    streamFactory: (_, p, _) => source(p),
    onDisconnect: onDisconnect == null ? null : (_) => onDisconnect(),
    sideEffects: transform == null
        ? null
        : KeyedTrooperSideEffects(
            transformRequestResult: (_, d, _) => transform(d),
          ),
  );
  return (
    accessor: t['k'],
    connect: (p) => t.connectKey('k', p),
    disconnect: () => t.disconnectKey('k'),
    isConnected: () => t.isConnectedKey('k'),
    trooper: t,
  );
}

class _SlowStorage implements StorageBackend {
  _SlowStorage({this.fail = false});
  final bool fail;
  final gate = Completer<void>();

  @override
  Future<String?> read(String key) async {
    await gate.future;
    if (fail) throw StateError('read failed');
    return null;
  }

  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<String?> delete(String key) async => null;
  @override
  Future<Set<String>> getAllKeys() async => {};
}

Future<Object?> _outcome(Future<Object?> future) => future
    .then<Object?>((v) => v, onError: (Object e) => e)
    .timeout(const Duration(seconds: 1), onTimeout: () => 'HANGS');

void main() {
  const a = (room: 1);
  const b = (room: 2);

  for (final (name, build) in <(String, _Build)>[
    ('StreamTrooper', _single),
    ('KeyedStreamTrooper', _keyed),
  ]) {
    group(name, () {
      test('get() fails when the source closes without data', () async {
        final s = build((_) => const Stream<int>.empty());
        expect(await _outcome(s.accessor.get(a)), isA<TrooperException>());
        expect(s.accessor.current().isLoading, isFalse);
        await s.trooper.dispose();
      });

      test('a source that closes while refreshing keeps the data', () async {
        final s = build((_) => Stream.value(7));
        expect(await _outcome(s.accessor.get(a)), 7);
        final empty = build((_) => const Stream<int>.empty());
        final sub = empty.accessor.stream.listen((_) {});
        (empty.trooper is StreamTrooper<int, _Room>)
            ? (empty.trooper as StreamTrooper<int, _Room>).set(3, a)
            : (empty.trooper as KeyedStreamTrooper<String, int, _Room>).setKey(
                'k',
                3,
                a,
              );
        await empty.connect(a);
        await pumpEventQueue();
        expect(empty.accessor.current().isRefreshing, isFalse);
        expect(empty.accessor.currentData(), 3);
        await sub.cancel();
        await s.trooper.dispose();
        await empty.trooper.dispose();
      });

      for (final (what, interrupt)
          in <(String, FutureOr<void> Function(_Subject))>[
            ('disconnect()', (s) => s.disconnect()),
            ('invalidate()', (s) => s.accessor.invalidate()),
            ('dispose()', (s) => s.trooper.dispose()),
            ('pause()', (s) => s.trooper.pause()),
          ]) {
        test('$what fails a waiting get() as cancelled', () async {
          final s = build((_) => StreamController<int>().stream);
          final read = _outcome(s.accessor.get(a));
          await pumpEventQueue();
          await interrupt(s);
          expect(await read, isA<TrooperCancelledException>());
          await s.trooper.dispose();
        });
      }

      test('a waiting get() never returns data of another parameter', () async {
        final sources = <int, StreamController<int>>{};
        final s = build(
          (p) => (sources[p.room] = StreamController<int>()).stream,
        );
        final first = _outcome(s.accessor.get(a));
        await pumpEventQueue();
        final second = _outcome(s.accessor.get(b));
        await pumpEventQueue();
        sources[2]!.add(22);
        expect(await second, 22);
        expect(await first, isA<TrooperCancelledException>());
        await s.trooper.dispose();
      });

      test('a finished get() keeps a connection others still need', () async {
        final source = StreamController<int>.broadcast();
        final s = build((_) => source.stream);
        final read = s.accessor.get(a);
        await pumpEventQueue();
        final sub = s.accessor.watch(initialParameter: a).listen((_) {});
        source.add(1);
        await read;
        await pumpEventQueue();
        expect(s.isConnected(), isTrue);
        await sub.cancel();
        await s.trooper.dispose();
      });

      test('get() keeps a connection opened with connect()', () async {
        final source = StreamController<int>.broadcast();
        final s = build((_) => source.stream);
        await s.connect(a);
        final read = s.accessor.get(a);
        source.add(1);
        expect(await read, 1);
        await pumpEventQueue();
        expect(s.isConnected(), isTrue);
        await s.trooper.dispose();
      });

      test('get() after a failed connection tries again', () async {
        var attempts = 0;
        final s = build((_) {
          if (attempts++ == 0) throw StateError('offline');
          return Stream.value(5);
        });
        expect(await _outcome(s.accessor.get(a)), isStateError);
        expect(await _outcome(s.accessor.get(a)), 5);
        await s.trooper.dispose();
      });

      test('disconnect() while storage is read opens no source', () async {
        var opened = 0;
        final storage = _SlowStorage();
        final s = build((_) {
          opened++;
          return StreamController<int>().stream;
        }, config: TrooperConfig(storage: storage));
        final connecting = s.connect(a);
        await pumpEventQueue();
        await s.disconnect();
        storage.gate.complete();
        await connecting;
        expect(opened, 0);
        await s.trooper.dispose();
      });

      test('a failing storage read does not fail get()', () async {
        final storage = _SlowStorage(fail: true)..gate.complete();
        final s = build(
          (_) => Stream.value(3),
          config: TrooperConfig(storage: storage),
        );
        expect(await _outcome(s.accessor.get(a)), 3);
        await s.trooper.dispose();
      });

      test('a throwing onDisconnect still closes the source', () async {
        final errors = <Object>[];
        var cancelled = false;
        await runZonedGuarded(() async {
          final source = StreamController<int>(
            onCancel: () => cancelled = true,
          );
          final s = build(
            (_) => source.stream,
            onDisconnect: () => throw StateError('hook'),
          );
          await s.connect(a);
          await s.trooper.dispose();
        }, (e, _) => errors.add(e));
        await pumpEventQueue();
        expect(cancelled, isTrue);
        expect(errors, [isStateError]);
      });

      test('onDisconnect runs once per connection', () async {
        var calls = 0;
        final s = build(
          (_) => StreamController<int>().stream,
          onDisconnect: () => calls++,
        );
        await s.connect(a);
        await s.disconnect();
        await s.disconnect();
        await s.trooper.dispose();
        expect(calls, 1);
      });

      test('pause() while connecting reconnects on resume()', () async {
        var opened = 0;
        final gate = Completer<Stream<int>>();
        final s = build(
          (_) => opened++ == 0 ? gate.future : Stream.fromIterable([9]),
        );
        final seen = <int>[];
        final sub = s.accessor
            .watch(initialParameter: a)
            .where((d) => d.isLoaded)
            .listen((d) => seen.add(d.dataOrNull!));
        await pumpEventQueue();
        await s.trooper.pause();
        gate.complete(StreamController<int>().stream);
        await pumpEventQueue();
        expect(s.isConnected(), isFalse);
        await s.trooper.resume();
        await pumpEventQueue();
        expect(seen, [9]);
        await sub.cancel();
        await s.trooper.dispose();
      });

      test('an async transform keeps the order of events', () async {
        final s = build(
          (_) => Stream.fromIterable([3, 2, 1]),
          transform: (v) =>
              Future.delayed(Duration(milliseconds: v * 5), () => v * 10),
        );
        final seen = <int>[];
        final sub = s.accessor
            .watch(initialParameter: a)
            .where((d) => d.isLoaded && !d.isRefreshing)
            .listen((d) => seen.add(d.dataOrNull!));
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(seen, [30, 20, 10]);
        await sub.cancel();
        await s.trooper.dispose();
      });

      test('a throwing transform becomes an error state', () async {
        final s = build(
          (_) => Stream.value(1),
          transform: (_) => throw StateError('bad frame'),
        );
        expect(await _outcome(s.accessor.get(a)), isStateError);
        await s.trooper.dispose();
      });

      test('purging also forgets the data shown with errors', () async {
        final sources = <StreamController<int>>[];
        final s = build((_) {
          sources.add(StreamController<int>());
          return sources.last.stream;
        });
        final sub = s.accessor.watch(initialParameter: a).listen((_) {});
        await pumpEventQueue();
        sources.last.add(1);
        await pumpEventQueue();
        await s.trooper.didChangeDependencies();
        await s.connect(a);
        sources.last.addError(StateError('down'));
        await pumpEventQueue();
        final state = s.accessor.current() as DataError<int>;
        expect(state.staleData, isNull);
        await sub.cancel();
        await s.trooper.dispose();
      });
    });
  }
}
