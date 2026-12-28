// Second round of adversarial tests, against the rewritten engine.
//
// More seeds for the two model tests:
// TROOPER_FUZZ_SEEDS=5000 dart test test/stress/round2_core_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

typedef _Id = ({int id});
typedef _Page = ({() filter, int page});

final int _seeds = int.parse(
  Platform.environment['TROOPER_FUZZ_SEEDS'] ?? '200',
);

void main() {
  group('invalidate() and clear()', () {
    test('N-01 clear() right after invalidate() loads nothing', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async => ++fetches,
      );
      final sub = q.watch(initialParameter: (), eager: true).listen((_) {});
      await settle();
      q
        ..invalidate()
        ..clear();
      await settle();
      final state = q.current();
      await sub.cancel();
      await q.dispose();
      expect(state, isA<DataInitial<int>>());
      expect(fetches, 1);
    });

    test('N-02 a key removed right after invalidate() stays away', () async {
      var fetches = 0;
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'orders',
        fetch: (_, _) async => ++fetches,
      );
      final sub = q
          .watchKey(1, initialParameter: (), eager: true)
          .listen((_) {});
      await settle();
      q.invalidate();
      await q.removeKey(1);
      await settle();
      final state = q.currentKey(1);
      await sub.cancel();
      await q.dispose();
      expect(state, isA<DataInitial<int>>());
      expect(fetches, 1);
    });

    test('N-03 invalidate() loads although storage cannot delete', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async => ++fetches,
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: _LockedStorage()),
      );
      final sub = q.watch(initialParameter: (), eager: true).listen((_) {});
      await settle();
      q.invalidate();
      await settle();
      final data = q.currentData();
      await sub.cancel();
      await q.dispose();
      expect(data, 2);
    });

    test('N-04 clear() on a source does not reload its feed', () async {
      var fetches = 0;
      final source = QueryTrooper<List<int>, _Page>(
        namespace: 'orders',
        fetch: (_) async => [++fetches],
      );
      final feed = _feedOver(source);
      final sub = feed.watch(initialParameter: (), eager: true).listen((_) {});
      await settle();
      source.clear();
      await settle();
      final state = feed.current();
      await sub.cancel();
      await feed.dispose();
      await source.dispose();
      expect(state.isInitial, isTrue);
      expect(fetches, 1);
    });

    test('N-05 clear() on a keyed source empties its feed', () async {
      final source = KeyedQueryTrooper<int, List<int>, _Page>(
        namespace: 'comments',
        fetch: (_, p) async => [p.page],
      );
      final feed = _feedOver(source[1]);
      await feed.get(());
      await source.clear();
      await settle();
      final state = feed.current();
      await feed.dispose();
      await source.dispose();
      expect(state.isInitial, isTrue);
    });

    test('N-06 a feed follows a source that releases its keys', () async {
      final source = KeyedQueryTrooper<int, List<int>, _Page>(
        namespace: 'comments',
        fetch: (_, p) async => [p.page],
        releaseUnwatchedKeys: true,
      );
      final feed = _feedOver(source[1]);
      await feed.get(());
      await settle();
      source.invalidateKey(1);
      await settle();
      final state = feed.current();
      await feed.dispose();
      await source.dispose();
      expect(state.isInitial, isTrue);
    });
  });

  group('queries', () {
    test('N-07 a slow L2 read does not undo a newer refresh', () async {
      final storage = GatedStorage()
        ..readGate = Completer<void>()
        ..seed(const QueryKey('user', ()), 'old');
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'new',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      q.get(()).ignore();
      await settle();
      await q.refresh(());
      storage.readGate!.complete();
      await settle();
      final shown = q.currentData();
      final read = await q.get(());
      await q.dispose();
      expect((shown, read), ('new', 'new'));
    });

    test('N-08 cancel policy: an old L2 read spares newer requests', () async {
      final storage = GatedStorage()..readGate = Completer<void>();
      final q = QueryTrooper<int, _Id>(
        namespace: 'search',
        fetch: (p) =>
            Future.delayed(const Duration(milliseconds: 5), () => p.id),
        codec: TrooperCodec.integer,
        config: TrooperConfig(
          storage: storage,
          conflictPolicy: QueryConflictPolicy.cancel,
        ),
      );
      q.get((id: 1)).ignore();
      await settle();
      final newest = _outcome(q.refresh((id: 2)));
      await Future<void>.delayed(Duration.zero);
      storage.readGate!.complete();
      final result = await newest;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final state = q.current();
      await q.dispose();
      expect(state.isLoading, isFalse, reason: 'the spinner never ends');
      expect(result, 2);
    });

    test('N-09 cancel policy: a, b, a in one tick loads a', () async {
      final q = QueryTrooper<int, _Id>(
        namespace: 'search',
        fetch: (p) =>
            Future.delayed(const Duration(milliseconds: 5), () => p.id),
        config: const TrooperConfig(conflictPolicy: QueryConflictPolicy.cancel),
      );
      q.get((id: 1)).ignore();
      await settle();
      q.get((id: 2)).ignore();
      final result = await _outcome(q.get((id: 1)));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final state = q.current();
      await q.dispose();
      expect(state.isLoading, isFalse, reason: 'the spinner never ends');
      expect(result, 1);
    });

    test(
      'N-10 get() after set() without cache does not load forever',
      () async {
        final gate = Completer<int>();
        final q = QueryTrooper<int, ()>(
          namespace: 'user',
          fetch: (_) => gate.future,
          config: const TrooperConfig.noCache(),
        );
        q.get(()).ignore();
        await settle();
        q.set(2, ());
        q.get(()).ignore();
        gate.complete(1);
        await settle();
        final state = q.current();
        await q.dispose();
        expect(state.isLoading, isFalse);
      },
    );

    test('N-11 two invalidations around a new parameter load it', () async {
      final q = QueryTrooper<int, _Id>(
        namespace: 'orders',
        fetch: (p) async => p.id,
      );
      final sub = q
          .watch(initialParameter: (id: 1), eager: true)
          .listen((_) {});
      await settle();
      q
        ..invalidate()
        ..trigger((id: 2))
        ..invalidate();
      await settle();
      final state = q.current();
      await sub.cancel();
      await q.dispose();
      expect(state.isLoading, isFalse, reason: 'the spinner never ends');
      expect(state.dataOrNull, 2);
    });

    test('N-12 parallel: a new read never shows an older response', () async {
      final gates = [for (var i = 0; i < 3; i++) Completer<int>()];
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) => gates[fetches++].future,
        config: const TrooperConfig.noCache(
          conflictPolicy: QueryConflictPolicy.parallel,
        ),
      );
      q.refresh(()).ignore();
      q.refresh(()).ignore();
      await settle();
      gates[1].complete(2);
      await settle();
      q.get(()).ignore();
      await settle();
      gates[0].complete(1);
      await settle();
      final data = q.currentData();
      await q.dispose();
      expect(data, isNot(1));
    });

    test('N-13 an error never carries data of another parameter', () async {
      final storage = GatedStorage()..readGate = Completer<void>();
      final gate = Completer<int>();
      final q = QueryTrooper<int, _Id>(
        namespace: 'user',
        fetch: (_) => gate.future,
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
      );
      q.get((id: 1)).ignore();
      await settle();
      q.set(2, (id: 2));
      storage.readGate!.complete();
      await settle();
      q.get((id: 1)).ignore();
      await settle();
      gate.completeError(StateError('offline'));
      await settle();
      final state = q.current();
      await q.dispose();
      expect((state as DataError<int>).staleData, isNull);
    });

    test('N-14 a failed parallel request keeps newer data', () async {
      final gates = [Completer<int>(), Completer<int>()];
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'user',
        fetch: (_) => gates[fetches++].future,
        config: const TrooperConfig(
          conflictPolicy: QueryConflictPolicy.parallel,
        ),
      );
      q.refresh(()).ignore();
      q.refresh(()).ignore();
      await settle();
      gates[0].complete(1);
      await settle();
      gates[1].completeError(StateError('offline'));
      await settle();
      final state = q.current();
      await q.dispose();
      expect((state as DataError<int>).staleData, 1);
    });

    test('N-15 disposing one screen spares the request of another', () async {
      final queue = TrooperQueryQueue();
      QueryTrooper<int, _Id> user() => QueryTrooper(
        namespace: 'user',
        fetch: (p) =>
            Future.delayed(const Duration(milliseconds: 5), () => p.id),
        queryQueue: queue,
      );
      final below = user();
      final top = user();
      final request = _outcome(below.get((id: 1)));
      await top.dispose();
      final result = await request;
      await below.dispose();
      await queue.dispose();
      expect(result, 1);
    });

    test('N-16 a dropped response does not reach onData last', () async {
      final gate = Completer<int>();
      final seen = <int>[];
      final q = QueryTrooper<int, ()>(
        namespace: 'user',
        fetch: (_) => gate.future,
        sideEffects: TrooperSideEffects(onData: (data, _) => seen.add(data)),
      );
      q.get(()).ignore();
      await settle();
      q.set(2, ());
      gate.complete(1);
      await settle();
      await q.dispose();
      expect(seen, [2]);
    });

    test('N-17 a paused trooper leaves a shared cache running', () async {
      final cache = CacheStore(
        evictionInterval: const Duration(milliseconds: 5),
      );
      final q = QueryTrooper<int, ()>(
        namespace: 'user',
        fetch: (_) async => 1,
        cache: cache,
      )..pause();
      await q.dispose();
      cache.put(
        const QueryKey('other', ()),
        1,
        timeToLive: const Duration(milliseconds: 1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final size = cache.size;
      await cache.dispose();
      expect(size, 0, reason: 'nothing is evicted any more');
    });
  });

  group('streams', () {
    test('N-18 get(b) never returns a while storage is read', () async {
      final storage = GatedStorage();
      final t = StreamTrooper<int, _Id>(
        namespace: 'price',
        streamFactory: (p, _) => Stream.value(p.id),
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
        keepAlive: true,
      );
      await t.connect((id: 1));
      await settle();
      storage.readGate = Completer<void>();
      final sub = t.watch(initialParameter: (id: 2)).listen((_) {});
      final result = _outcome(t.get((id: 2)));
      await settle();
      storage.readGate!.complete();
      final value = await result;
      await sub.cancel();
      await t.dispose();
      expect(value, 2);
    });

    test('N-19 get(a) never returns what was set for b', () async {
      final source = StreamController<int>.broadcast();
      final t = StreamTrooper<int, _Id>(
        namespace: 'price',
        streamFactory: (_, _) => source.stream,
        config: const TrooperConfig.noCache(),
        keepAlive: true,
      );
      await t.connect((id: 1));
      t.set(2, (id: 2));
      final result = _outcome(t.get((id: 1)));
      await settle();
      source.add(1);
      final value = await result;
      await t.dispose();
      expect(value, 1);
    });

    test('N-20 refresh() does not return the persisted value', () async {
      final storage = GatedStorage()..seed(const QueryKey('price', ()), '1');
      final t = StreamTrooper<int, ()>(
        namespace: 'price',
        streamFactory: (_, _) => Stream.value(2),
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
      );
      final value = await t.refresh(());
      await t.dispose();
      expect(value, 2);
    });

    for (final (id, what, source) in [
      ('N-21', 'a source that closes', () => Stream.value(1)),
      ('N-22', 'a source that fails', () => throw StateError('offline')),
    ]) {
      test('$id $what cancels its token', () async {
        late TrooperCancelToken token;
        final t = StreamTrooper<int, ()>(
          namespace: 'chat',
          streamFactory: (_, _) => source(),
          // Where an app starts its heartbeat timer.
          onConnect: (_, cancelToken) => token = cancelToken,
          keepAlive: true,
        );
        await t.connect(());
        await settle();
        await t.dispose();
        expect(token.isCancelled, isTrue, reason: 'the heartbeat runs on');
      });
    }

    test('N-23 a keepAlive stream opened by get() resumes', () async {
      final t = _chat(keepAlive: true);
      t.get(()).ignore();
      await settle();
      t.set(1, ());
      await settle();
      final before = t.isConnected;
      t.pause();
      t.resume();
      await settle();
      final after = t.isConnected;
      await t.dispose();
      expect((before, after), (true, true));
    });

    for (final (id, name, close) in [
      ('N-24', 'clear()', (StreamTrooper<int, ()> t) => t.clear()),
      ('N-25', 'disconnect()', (StreamTrooper<int, ()> t) => t.disconnect()),
    ]) {
      test('$id $name while paused outlasts resume()', () async {
        final t = _chat(keepAlive: true);
        await t.connect(());
        t.pause();
        close(t);
        t.resume();
        await settle();
        final isOpen = t.isConnected;
        await t.dispose();
        expect(isOpen, isFalse);
      });
    }

    test('N-26 invalidate() keeps a disconnected stream closed', () async {
      final t = _chat(keepAlive: true);
      await t.connect(());
      await t.disconnect();
      t.invalidate();
      await settle();
      final isOpen = t.isConnected;
      await t.dispose();
      expect(isOpen, isFalse, reason: 'nobody watches it');
    });

    test('N-27 recover() opens nothing that nobody watches', () async {
      var isOffline = true;
      final t = StreamTrooper<int, ()>(
        namespace: 'chat',
        streamFactory: (_, _) => isOffline
            ? throw StateError('offline')
            : StreamController<int>().stream,
      );
      await _outcome(t.get(()));
      isOffline = false;
      await t.recover();
      await settle();
      final isOpen = t.isConnected;
      await t.dispose();
      expect(isOpen, isFalse, reason: 'nothing ever closes it');
    });

    test('N-28 invalidate() while paused keeps the data visible', () async {
      final t = _chat();
      final sub = t.watch(initialParameter: ()).listen((_) {});
      t
        ..set(1, ())
        ..pause()
        ..invalidate()
        ..resume();
      await settle();
      final state = t.current();
      await sub.cancel();
      await t.dispose();
      expect(state, isA<DataRefreshing<int>>());
    });

    test('N-29 resume() opens nothing after the last watcher left', () async {
      final t = _chat();
      final sub = t.watch(initialParameter: ()).listen((_) {});
      t
        ..set(1, ())
        ..pause()
        ..trigger(());
      await sub.cancel();
      await settle();
      t.resume();
      await settle();
      final isOpen = t.isConnected;
      await t.dispose();
      expect(isOpen, isFalse, reason: 'nobody watches it');
    });

    test('N-30 listening after dispose() opens no source', () async {
      var opened = 0;
      final t = StreamTrooper<int, ()>(
        namespace: 'chat',
        streamFactory: (_, _) {
          opened++;
          return StreamController<int>().stream;
        },
      );
      final stream = t.watch(initialParameter: ());
      await t.dispose();
      await stream.listen((_) {}).cancel();
      expect(opened, 0);
    });

    test('N-31 pause() closes a key watched again after clear()', () async {
      final source = StreamController<int>.broadcast();
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'chat',
        streamFactory: (_, _, _) => source.stream,
      );
      final stream = t.watchKey(1, initialParameter: ());
      await stream.listen((_) {}).cancel();
      await t.clear();
      final sub = stream.listen((_) {});
      await settle();
      final isTracked = t.isConnectedKey(1);
      t.pause();
      await settle();
      final isOpen = source.hasListener;
      await sub.cancel();
      await t.dispose();
      expect(isOpen, isFalse, reason: 'tracked: $isTracked');
    });

    test('N-32 an error keeps the value that was set last', () async {
      final source = StreamController<int>.broadcast();
      final t = StreamTrooper<int, ()>(
        namespace: 'price',
        streamFactory: (_, _) => source.stream,
        keepAlive: true,
      );
      await t.connect(());
      source.add(1);
      await settle();
      t.set(2, ());
      source.addError(StateError('offline'));
      await settle();
      final state = t.current();
      await t.dispose();
      expect((state as DataError<int>).staleData, 2);
    });
  });

  group('releaseUnwatchedKeys', () {
    test('N-33 releases a stream key after getKey()', () async {
      final t = KeyedStreamTrooper<int, int, ()>(
        namespace: 'chat',
        streamFactory: (key, _, _) => Stream.value(key),
        releaseUnwatchedKeys: true,
      );
      await t.getKey(1, ());
      await settle();
      final keys = t.activeKeys;
      await t.dispose();
      expect(keys, isEmpty);
    });

    test('N-34 releases a key set during its request', () async {
      final gate = Completer<int>();
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'item',
        fetch: (_, _) => gate.future,
        releaseUnwatchedKeys: true,
      );
      final request = q.getKey(1, ());
      await settle();
      q.setKey(1, 5, ());
      gate.complete(1);
      await request;
      await settle();
      final keys = q.activeKeys;
      await q.dispose();
      expect(keys, isEmpty);
    });

    test('N-35 releases a key whose parameter changed', () async {
      final gate = Completer<int>();
      final q = KeyedQueryTrooper<int, int, _Id>(
        namespace: 'item',
        fetch: (_, p) => p.id == 1 ? gate.future : Future.value(2),
        releaseUnwatchedKeys: true,
      );
      final request = q.getKey(1, (id: 1));
      await settle();
      await q.getKey(1, (id: 2));
      gate.complete(1);
      await request;
      await settle();
      final keys = q.activeKeys;
      await q.dispose();
      expect(keys, isEmpty);
    });

    test('N-36 releases keys once watchAll() has no listener', () async {
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'item',
        fetch: (key, _) async => key,
        releaseUnwatchedKeys: true,
      );
      final sub = q.watchAll().listen((_) {});
      await q.getAll([1, 2], ());
      await settle();
      await sub.cancel();
      await settle();
      final keys = q.activeKeys;
      await q.dispose();
      expect(keys, isEmpty);
    });
  });

  group('mutations', () {
    for (final (id, what, stop) in [
      (
        'N-37',
        'disposed',
        (TrooperMutation<int, ()> m, TrooperCancelToken _) => m.dispose(),
      ),
      (
        'N-38',
        'cancelled',
        (TrooperMutation<int, ()> _, TrooperCancelToken t) => t.cancel(),
      ),
    ]) {
      test('$id a mutation $what during onStarted is not sent', () async {
        final gate = Completer<void>();
        final token = TrooperCancelToken();
        var sent = 0;
        final pay = TrooperMutation<int, ()>(
          namespace: 'pay',
          action: (_) async => ++sent,
          sideEffects: TrooperMutationSideEffects(
            onStarted: (_) => gate.future,
          ),
        );
        final result = _outcome(pay((), cancelToken: token));
        await settle();
        stop(pay, token);
        gate.complete();
        await result;
        await pay.dispose();
        expect(sent, 0);
      });
    }
  });

  group('random sequences', () {
    test('N-39 queries', () => _runModel(_runQuery), timeout: _long);
    test('N-40 streams', () => _runModel(_runStream), timeout: _long);
  });
}

const _long = Timeout.factor(20);

/// The value of [future], or its error.
Future<Object?> _outcome(Future<Object?> future) => mustFinish(
  future.then<Object?>((value) => value, onError: (Object e) => e),
  'a caller',
);

LoadMore<List<int>, (), int> _feedOver(Accessor<List<int>, _Page> source) =>
    LoadMore(
      source: source,
      initialPageParam: 1,
      nextPageParam: (_, all) => all.length + 1,
    );

StreamTrooper<int, ()> _chat({bool keepAlive = false}) => StreamTrooper(
  namespace: 'chat',
  streamFactory: (_, _) => StreamController<int>().stream,
  keepAlive: keepAlive,
);

/// Storage that can write but not delete, e.g. a full or read-only disk.
class _LockedStorage extends GatedStorage {
  @override
  Future<String?> delete(String key) async => throw StateError('locked');
}

/// Storage with a random latency that runs its calls one after another.
class _SlowStorage implements StorageBackend {
  _SlowStorage(this._random);

  final Random _random;
  final Map<String, String> data = {};
  Future<void> _tail = Future.value();

  Future<R> _later<R>(R Function() run) {
    final turns = _random.nextInt(4);
    final result = _tail.then((_) async {
      await settle(turns);
      return run();
    });
    _tail = result;
    return result;
  }

  @override
  Future<String?> read(String key) => _later(() => data[key]);

  @override
  Future<void> write(String key, String value) =>
      _later(() => data[key] = value);

  @override
  Future<String?> delete(String key) => _later(() => data.remove(key));

  @override
  Future<Set<String>> getAllKeys() => _later(() => data.keys.toSet());
}

/// What one seed did, and the first rule it broke.
class _Log {
  _Log(this.seed);
  final int seed;
  final List<String> steps = [];
  String? broken;

  void add(String step) => steps.add(step);

  void check(bool isFine, String rule) {
    if (!isFine) broken ??= '$rule (seed $seed)\n    ${steps.join(', ')}';
  }
}

/// Plays all seeds in real time, because `StreamSubscription.cancel()`
/// completes outside of fake_async. Batches of 200 run at once.
Future<void> _runModel(Future<void> Function(Random, _Log) play) async {
  final broken = <String>[];
  Future<void> run(int seed) async {
    final log = _Log(seed);
    await play(Random(seed), log).timeout(
      const Duration(seconds: 60),
      onTimeout: () => log.check(false, 'dispose() hangs'),
    );
    if (log.broken case final rule?) broken.add(rule);
  }

  final errors = await uncaughtErrorsOf(() async {
    for (var first = 0; first < _seeds; first += 200) {
      final last = min(first + 200, _seeds);
      await Future.wait([for (var s = first; s < last; s++) run(s)]);
    }
  });
  // The shortest sequences are the easiest to understand.
  broken.sort((a, b) => a.length - b.length);
  expect(
    broken,
    isEmpty,
    reason: '${broken.length} of $_seeds:\n${broken.take(8).join('\n')}',
  );
  expect(errors, isEmpty);
}

/// Values are `parameter * 1000 + version`; a higher version is newer.
Future<void> _runQuery(Random random, _Log log) async {
  final hasCache = random.nextInt(4) > 0;
  final storage = random.nextBool() ? _SlowStorage(random) : null;
  final policy = QueryConflictPolicy.values[random.nextInt(3)];
  final deduplicates = random.nextInt(4) > 0;
  final fails = random.nextBool();
  final isKeyed = random.nextBool();
  log.add(
    '${policy.name} cache=$hasCache l2=${storage != null} '
    'deduplicate=$deduplicates fails=$fails keyed=$isKeyed',
  );

  var version = 0;
  Future<int> fetch(int id) async {
    final value = id * 1000 + ++version;
    await settle(random.nextInt(8));
    if (fails && random.nextInt(4) == 0) throw const FormatException();
    return value;
  }

  final config = TrooperConfig(
    timeToLive: hasCache ? const Duration(hours: 1) : Duration.zero,
    conflictPolicy: policy,
    deduplicate: deduplicates,
    storage: storage,
    // A retry is newer than its request, which only confuses parallel ones.
    retryPolicy:
        policy != QueryConflictPolicy.parallel && random.nextInt(3) == 0
        ? const RetryPolicy(maxRetries: 1, delay: Duration.zero)
        : null,
  );
  final single = QueryTrooper<int, _Id>(
    namespace: 'single',
    fetch: (p) => fetch(p.id),
    codec: TrooperCodec.integer,
    config: config,
  );
  final keyed = KeyedQueryTrooper<String, int, _Id>(
    namespace: 'keyed',
    fetch: (_, p) => fetch(p.id),
    codec: TrooperCodec.integer,
    config: config,
  );
  final query = isKeyed ? keyed['k'] : single;
  int? lastId() => (isKeyed ? keyed.lastParamOf('k') : single.lastParam)?.id;

  final watchers = <StreamSubscription<Object?>>[];
  final newest = <int, int>{};
  var pending = 0;
  var outdated = 0; // versions up to this one were invalidated or cleared
  var isCleared = false;

  void check({bool isIdle = false}) {
    final state = query.current();
    final shown = switch (state) {
      DataError(:final staleData) => staleData,
      _ => state.dataOrNull,
    };
    if (shown != null) {
      final id = shown ~/ 1000;
      log.check(lastId() == id, 'shows data of another parameter');
      log.check(shown >= (newest[id] ?? 0), 'newer data is replaced');
      newest[id] = max(shown, newest[id] ?? 0);
      if (state.isLoaded && !state.isRefreshing) {
        log.check(shown % 1000 > outdated, 'shows invalidated data as loaded');
      }
    }
    if (!isIdle) return;
    log.check(pending == 0, 'a caller hangs');
    log.check(!state.isLoading, 'loads forever');
    if (isCleared) log.check(state.isInitial, 'loads after clear()');
  }

  void read(int id, {required bool forceRefresh}) {
    isCleared = false;
    pending++;
    query
        .get((id: id), forceRefresh: forceRefresh)
        .then(
          (v) => log.check(v ~/ 1000 == id, 'get() returns another parameter'),
          onError: (Object e) => log.check(
            e is TrooperCancelledException || e is FormatException,
            'get() fails with $e',
          ),
        )
        .whenComplete(() => pending--)
        .ignore();
  }

  for (var i = 0; i < 20 && log.broken == null; i++) {
    final id = 1 + random.nextInt(2);
    switch (random.nextInt(10)) {
      case 0 || 1 || 2:
        log.add('get $id');
        read(id, forceRefresh: false);
      case 3 || 4:
        log.add('refresh $id');
        read(id, forceRefresh: true);
      case 5:
        log.add('set $id');
        isCleared = false;
        final value = id * 1000 + ++version;
        isKeyed
            ? keyed.setKey('k', value, (id: id))
            : single.set(value, (id: id));
        log.check(query.currentData() == value, 'set() is not visible');
      case 6:
        log.add('invalidate');
        outdated = version;
        query.invalidate();
      case 7:
        log.add('clear');
        outdated = version;
        isCleared = true;
        isKeyed ? keyed.clear().ignore() : single.clear();
        log.check(query.current().isInitial, 'clear() leaves data');
      case 8:
        log.add('watch $id');
        final bound = query.withParams((id: id));
        watchers.add(
          bound.watch(initialParameter: (), eager: true).listen((_) {}),
        );
        isCleared = false;
      case 9 when watchers.isNotEmpty:
        log.add('unwatch');
        watchers.removeLast().cancel().ignore();
      default:
    }
    final turns = random.nextInt(3) == 0 ? 0 : random.nextInt(5);
    log.add('wait $turns');
    for (var turn = 0; turn < turns; turn++) {
      await settle(1);
      check();
    }
    if (random.nextInt(6) == 0) {
      log.add('idle');
      await settle(60);
      check(isIdle: true);
    }
  }
  await settle(60);
  check(isIdle: true);

  read(1, forceRefresh: true);
  await settle(1);
  await single.dispose();
  await keyed.dispose();
  await settle(2);
  log.check(pending == 0, 'a caller hangs after dispose()');
  for (final watcher in watchers) {
    watcher.cancel().ignore();
  }
}

/// One connection that the stream model handed out.
class _Upstream {
  _Upstream(this.id, this.token);
  final int id;
  final TrooperCancelToken token;
  bool isOpen = false;
  late final StreamController<int> source = StreamController(
    onListen: () => isOpen = true,
    onCancel: () => isOpen = false,
  );
}

Future<void> _runStream(Random random, _Log log) async {
  final hasCache = random.nextInt(3) > 0;
  final storage = random.nextBool() ? _SlowStorage(random) : null;
  final keepAlive = random.nextInt(3) == 0;
  final opensLater = random.nextBool();
  log.add(
    'keepAlive=$keepAlive cache=$hasCache l2=${storage != null} '
    'opensLater=$opensLater',
  );

  // What the caller asked for. A connection is only expected if [isWanted],
  // and only allowed without watchers if it [isConnected] explicitly.
  var isWanted = false;
  var isConnected = false;
  var isPaused = false;
  int? lastId;

  final upstreams = <_Upstream>[];
  final failed = <TrooperCancelToken>[];
  final t = StreamTrooper<int, _Id>(
    namespace: 'fuzz',
    codec: TrooperCodec.integer,
    config: TrooperConfig(
      timeToLive: hasCache ? const Duration(hours: 1) : Duration.zero,
      storage: storage,
    ),
    keepAlive: keepAlive,
    streamFactory: (p, token) {
      if (random.nextInt(8) == 0) {
        log.add('(open fails)');
        failed.add(token);
        // After connect(), recover() may open it again without a watcher.
        isWanted = isPaused = false;
        throw const FormatException();
      }
      final upstream = _Upstream(p.id, token);
      upstreams.add(upstream);
      return opensLater
          ? Future.delayed(Duration.zero, () => upstream.source.stream)
          : upstream.source.stream;
    },
  );

  final watchers = <StreamSubscription<Object?>>[];
  var version = 0;
  var pending = 0;

  void check() {
    final open = upstreams.where((u) => u.isOpen).toList();
    final state = t.current();
    log.check(open.length <= 1, 'two sources are open');
    log.check(open.isEmpty || t.isConnected, 'a source is open unnoticed');
    log.check(
      t.isConnected || !state.isLoading,
      'loads although it is disconnected',
    );
    if (pending == 0 && watchers.isEmpty && !keepAlive && !isConnected) {
      log.check(!t.isConnected, 'a source nobody uses stays open');
    }
    if (watchers.isNotEmpty && isWanted) {
      log.check(t.isConnected, 'a watched source is not open');
    }
    final shown = switch (state) {
      DataError(:final staleData) => staleData,
      _ => state.dataOrNull,
    };
    if (shown != null && open.isNotEmpty) {
      log.check(shown ~/ 1000 == open.first.id, 'shows another parameter');
    }
  }

  for (var i = 0; i < 25 && log.broken == null; i++) {
    final id = 1 + random.nextInt(2);
    final live = upstreams
        .where((u) => u.isOpen && !u.source.isClosed)
        .lastOrNull;
    switch (random.nextInt(15)) {
      case 0 || 1:
        log.add('watch $id');
        lastId = id;
        isWanted = true;
        isPaused = false;
        watchers.add(
          t
              .withParams((id: id))
              .watch(initialParameter: ())
              .listen((_) {}, onError: (_) {}),
        );
      case 2 when watchers.isNotEmpty:
        log.add('unwatch');
        watchers.removeLast().cancel().ignore();
        if (watchers.isEmpty && !keepAlive) isWanted = isConnected = false;
      case 3:
        log.add('connect $id');
        lastId = id;
        isWanted = isConnected = true;
        isPaused = false;
        t.connect((id: id)).ignore();
      case 4:
        log.add('disconnect');
        isWanted = isConnected = isPaused = false;
        t.disconnect().ignore();
      case 5 || 6 || 7:
        final forceRefresh = random.nextInt(3) == 0;
        log.add(forceRefresh ? 'refresh $id' : 'get $id');
        // It may move the connection to another parameter, or end a pause.
        if (lastId != id) isWanted = false;
        isPaused = false;
        lastId = id;
        pending++;
        t
            .get((id: id), forceRefresh: forceRefresh)
            .then(
              (v) =>
                  log.check(v ~/ 1000 == id, 'get() returns another parameter'),
              onError: (Object e) => log.check(
                e is TrooperCancelledException || e is FormatException,
                'get() fails with $e',
              ),
            )
            .whenComplete(() => pending--)
            .ignore();
      case 8 when live != null && live.id == lastId && pending == 0:
        log.add('set ${live.id}');
        t.set(live.id * 1000 + ++version, (id: live.id));
      case 9 || 10 when live != null:
        switch (random.nextInt(6)) {
          case 0:
            log.add('error');
            live.source.addError(const FormatException());
          case 1:
            log.add('done');
            live.source.close().ignore();
            await settle(8);
            // A get() from before pause() may have opened it and ended the pause.
            isWanted = isConnected = isPaused = false;
          default:
            log.add('data');
            live.source.add(live.id * 1000 + ++version);
        }
      case 11:
        log.add('invalidate');
        t.invalidate();
      case 12:
        log.add('clear');
        isWanted = isConnected = isPaused = false;
        t.clear();
        log.check(t.current().isInitial, 'clear() leaves data');
        log.check(!t.isConnected, 'clear() leaves a connection');
      case 13:
        log.add('pause');
        if (isWanted) isPaused = true;
        isWanted = false;
        t.pause();
        log.check(!t.isConnected, 'pause() leaves a connection');
      case 14 when random.nextBool():
        log.add('resume');
        if (isPaused && (watchers.isNotEmpty || isConnected)) isWanted = true;
        isPaused = false;
        t.resume();
      case 14:
        log.add('recover');
        t.recover();
      default:
    }
    if (random.nextInt(3) > 0) {
      log.add('wait');
      await settle(12);
      check();
    }
  }

  await settle(12);
  await t.dispose();
  await settle(2);
  log.check(pending == 0, 'a caller hangs after dispose()');
  log.check(!upstreams.any((u) => u.isOpen), 'a source outlives dispose()');
  log.check(
    [...failed, ...upstreams.map((u) => u.token)].every((t) => t.isCancelled),
    'a token is never cancelled',
  );
  for (final watcher in watchers) {
    watcher.cancel().ignore();
  }
}
