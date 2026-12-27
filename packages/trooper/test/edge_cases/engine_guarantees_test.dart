import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

const _codec = TrooperCodec.string;

/// Storage whose reads wait for [gate], to run something while a read is open.
class _GatedStorage implements StorageBackend {
  final InMemoryStorageBackend inner = InMemoryStorageBackend();
  Completer<void>? gate;
  int writes = 0;
  bool failReads = false;

  @override
  Future<String?> read(String key) async {
    // Like a real backend, the read sees the value from when it started.
    final value = await inner.read(key);
    await gate?.future;
    if (failReads) throw StateError('read failed');
    return value;
  }

  @override
  Future<void> write(String key, String value) {
    writes++;
    return inner.write(key, value);
  }

  @override
  Future<String?> delete(String key) => inner.delete(key);

  @override
  Future<Set<String>> getAllKeys() => inner.getAllKeys();

  Future<void> seed(QueryKey key, String value) => inner.write(
    key.storageKey,
    StorageEnvelope(
      payload: _codec.encode(value),
      createdAt: DateTime.now(),
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      timeToLiveMillis: 3600000,
    ).encode(),
  );
}

typedef _IdParam = ({int id});

/// One fetching trooper, single or keyed, behind the same handles.
typedef _Subject = ({
  Accessor<String, _IdParam> accessor,
  void Function(String value, _IdParam param) set,
  Future<void> Function() dispose,
  QueryKey Function(_IdParam param) key,
});

typedef _Build =
    _Subject Function({
      Future<String> Function(_IdParam param)? fetch,
      TrooperConfig config,
      TrooperQueryQueue? queue,
      Persistence<String> persist,
      void Function()? onData,
      void Function()? onStarted,
      FutureOr<String> Function(String)? transform,
    });

_Subject _single({
  Future<String> Function(_IdParam param)? fetch,
  TrooperConfig config = const TrooperConfig(),
  TrooperQueryQueue? queue,
  Persistence<String> persist = Persistence.none,
  void Function()? onData,
  void Function()? onStarted,
  FutureOr<String> Function(String)? transform,
}) {
  final t = QueryTrooper<String, _IdParam>(
    namespace: 'eg_q',
    persist: persist,
    config: config,
    queryQueue: queue,
    fetch: fetch ?? (p) async => 'net-${p.id}',
    sideEffects: TrooperSideEffects(
      onData: (_, _) => onData?.call(),
      onRequestStarted: (_) => onStarted?.call(),
      transformRequestResult: transform == null ? null : (d, _) => transform(d),
    ),
  );
  return (
    accessor: t.accessor,
    set: t.set,
    dispose: t.dispose,
    key: (p) => QueryKey('eg_q', p),
  );
}

_Subject _keyed({
  Future<String> Function(_IdParam param)? fetch,
  TrooperConfig config = const TrooperConfig(),
  TrooperQueryQueue? queue,
  Persistence<String> persist = Persistence.none,
  void Function()? onData,
  void Function()? onStarted,
  FutureOr<String> Function(String)? transform,
}) {
  final t = KeyedQueryTrooper<String, String, _IdParam>(
    namespace: 'eg_kq',
    persist: persist,
    config: config,
    queryQueue: queue,
    fetch: (_, p) => fetch?.call(p) ?? Future.value('net-${p.id}'),
    sideEffects: KeyedTrooperSideEffects(
      onData: (_, _, _) => onData?.call(),
      onRequestStarted: (_, _) => onStarted?.call(),
      transformRequestResult: transform == null
          ? null
          : (_, d, _) => transform(d),
    ),
  );
  return (
    accessor: t['k'],
    set: (v, p) => t.setKey('k', v, p),
    dispose: t.dispose,
    key: (p) => QueryKey.keyed('eg_kq', key: 'k', parameter: p),
  );
}

void main() {
  const one = (id: 1);
  const two = (id: 2);

  for (final (name, build) in <(String, _Build)>[
    ('QueryTrooper', _single),
    ('KeyedQueryTrooper', _keyed),
  ]) {
    group(name, () {
      group('while a storage read is open,', () {
        late _GatedStorage storage;
        late _Subject subject;
        late Future<Object?> read;

        setUp(() async {
          storage = _GatedStorage()..gate = Completer<void>();
          subject = build(persist: storage.string);
          await storage.seed(subject.key(one), 'stored');
          read = subject.accessor
              .get(one)
              .then<Object?>((v) => v, onError: (Object e) => e);
          await pumpEventQueue();
        });

        test('set() wins over the stored value', () async {
          subject.set('mine', one);
          storage.gate!.complete();
          expect(await read, 'mine');
          await pumpEventQueue();
          expect(subject.accessor.currentData(), 'mine');
          expect(await subject.accessor.get(one), 'mine');
        });

        test('invalidate() does not bring the purged value back', () async {
          subject.accessor.invalidate();
          storage.gate!.complete();
          expect(await read, isNot('stored'));
          await pumpEventQueue();
          expect(subject.accessor.currentData(), isNot('stored'));
        });

        test('data of another parameter is not shown', () async {
          storage.gate!.complete();
          await read;
          expect(subject.accessor.currentData(), 'stored');

          storage.gate = Completer<void>();
          final second = subject.accessor.get(two);
          expect(subject.accessor.current(), isA<DataLoading<String>>());

          // Back to loaded data, then join the read that is still open.
          await subject.accessor.get(one);
          expect(subject.accessor.currentData(), 'stored');
          final joined = subject.accessor.get(two);
          expect(subject.accessor.current(), isA<DataLoading<String>>());

          storage.gate!.complete();
          expect(await Future.wait([second, joined]), ['net-2', 'net-2']);
          expect(subject.accessor.currentData(), 'net-2');
        });

        test('a newer parameter keeps its own state', () async {
          final states = <StatefulData<String>>[];
          final sub = subject.accessor.stream.listen(states.add);
          final second = subject.accessor.get(two);
          storage.gate!.complete();
          expect(await second, 'net-2');
          await read;
          await pumpEventQueue();
          expect(subject.accessor.currentData(), 'net-2');
          expect(
            states.map((s) => s.dataOrNull),
            isNot(contains('stored')),
            reason: 'the value of parameter 1 must not show under parameter 2',
          );
          await sub.cancel();
        });

        test('dispose() keeps the persisted entry', () async {
          await subject.dispose();
          storage.gate!.complete();
          expect(await read, isA<TrooperCancelledException>());
          await pumpEventQueue();
          expect(await storage.getAllKeys(), hasLength(1));
        });
      });

      test('deduplicated gets run side effects and L2 write once', () async {
        final storage = _GatedStorage();
        var started = 0;
        var data = 0;
        final gate = Completer<String>();
        final subject = build(
          fetch: (_) => gate.future,
          persist: storage.string,
          onStarted: () => started++,
          onData: () => data++,
        );
        final loaded = <StatefulData<String>>[];
        final sub = subject.accessor.stream
            .where((s) => s.isLoaded)
            .listen(loaded.add);
        final all = [for (var i = 0; i < 10; i++) subject.accessor.get(one)];
        await pumpEventQueue();
        gate.complete('v');
        expect(await Future.wait(all), everyElement('v'));
        await pumpEventQueue();
        expect(started, 1);
        expect(data, 1);
        expect(storage.writes, 1);
        expect(loaded, hasLength(1));
        await sub.cancel();
        await subject.dispose();
      });

      test('transformRequestResult is applied', () async {
        final subject = build(transform: (d) => '$d!');
        expect(await subject.accessor.get(one), 'net-1!');
        expect(subject.accessor.currentData(), 'net-1!');
        await subject.dispose();
      });

      test('invalidate() during an async transform drops the result', () async {
        final gate = Completer<String>();
        final subject = build(transform: (_) => gate.future);
        final result = subject.accessor
            .get(one)
            .then<Object?>((v) => v, onError: (Object e) => e);
        await pumpEventQueue();
        subject.accessor.invalidate();
        gate.complete('late');
        await result;
        await pumpEventQueue();
        expect(subject.accessor.current(), isA<DataInitial<String>>());
        await subject.dispose();
      });

      test('a cancelled fetch does not leave the state loading', () async {
        final subject = build(
          fetch: (_) async => throw const TrooperCancelledException(),
        );
        await expectLater(
          subject.accessor.get(one),
          throwsA(isA<TrooperCancelledException>()),
        );
        expect(subject.accessor.current(), isA<DataInitial<String>>());
        await subject.dispose();
      });

      test('a cancelled refresh keeps the loaded data', () async {
        var calls = 0;
        final subject = build(
          fetch: (_) async =>
              calls++ == 0 ? 'v' : throw const TrooperCancelledException(),
        );
        await subject.accessor.get(one);
        await expectLater(
          subject.accessor.refresh(one),
          throwsA(isA<TrooperCancelledException>()),
        );
        final state = subject.accessor.current();
        expect(state.isRefreshing, isFalse);
        expect(state.dataOrNull, 'v');
        await subject.dispose();
      });

      test('dispose with a shared queue stops retries of this trooper', () {
        fakeAsync((async) {
          final queue = TrooperQueryQueue();
          var calls = 0;
          final subject = build(
            queue: queue,
            fetch: (_) async {
              calls++;
              throw StateError('down');
            },
            config: const TrooperConfig(
              retryPolicy: RetryPolicy.linear(
                maxRetries: 100,
                delay: Duration(seconds: 1),
              ),
            ),
          );
          subject.accessor.get(one).then((_) {}, onError: (_) {});
          async.flushMicrotasks();
          subject.dispose();
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
          async.elapse(const Duration(minutes: 5));
          expect(calls, 1);
          expect(queue.activeCount, 0);
        });
      });

      test('an error never carries data of another parameter', () async {
        final subject = build(
          fetch: (p) async => p.id == 1 ? 'one' : throw StateError('down'),
        );
        await subject.accessor.get(one);
        await expectLater(subject.accessor.get(two), throwsStateError);
        final state = subject.accessor.current() as DataError<String>;
        expect(state.staleData, isNull);
        await subject.dispose();
      });
    });
  }

  group('TrooperQueryQueue', () {
    test('a throwing retryWhen fails the request instead of hanging', () async {
      final queue = TrooperQueryQueue();
      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final result = queue.execute<String>(
          key: const QueryKey('eg', ()),
          action: (_) async => throw StateError('down'),
          retryPolicy: RetryPolicy(
            retryWhen: (e) => throw ArgumentError('bug'),
          ),
        );
        await expectLater(
          result.timeout(const Duration(seconds: 1)),
          throwsStateError,
        );
      }, (e, _) => uncaught.add(e));
      expect(uncaught, [isArgumentError]);
      expect(queue.activeCount, 0);
    });

    test('cancel during backoff frees the timer at once', () {
      fakeAsync((async) {
        final queue = TrooperQueryQueue();
        const key = QueryKey('eg', ());
        Object? error;
        queue
            .execute<String>(
              key: key,
              action: (_) async => throw StateError('down'),
              retryPolicy: const RetryPolicy(delay: Duration(minutes: 1)),
            )
            .then(
              (_) {},
              onError: (Object e) {
                error = e;
              },
            );
        async.flushMicrotasks();
        queue.cancel(key);
        async.flushMicrotasks();
        expect(error, isA<TrooperCancelledException>());
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('a final timeout cancels the token', () {
      fakeAsync((async) {
        final queue = TrooperQueryQueue();
        late TrooperCancelToken token;
        queue
            .execute<String>(
              key: const QueryKey('eg', ()),
              action: (t) {
                token = t;
                return Completer<String>().future;
              },
              timeout: const Duration(seconds: 1),
            )
            .then((_) {}, onError: (_) {});
        async.elapse(const Duration(seconds: 2));
        expect(token.isCancelled, isTrue);
      });
    });
  });

  group('RetryPolicy', () {
    test('backoff stays at maxDelay for any attempt', () {
      const policy = RetryPolicy.exponential(
        maxRetries: 5000,
        maxDelay: Duration(seconds: 30),
        jitter: 0,
      );
      for (final attempt in [10, 45, 46, 60, 1024, 5000]) {
        expect(
          policy.delayForAttempt(attempt),
          const Duration(seconds: 30),
          reason: 'attempt $attempt',
        );
      }
    });

    test('backoff without maxDelay never gets negative', () {
      const policy = RetryPolicy.exponential(maxRetries: 5000, jitter: 0);
      var last = Duration.zero;
      for (var attempt = 1; attempt < 2000; attempt++) {
        final delay = policy.delayForAttempt(attempt);
        expect(delay, greaterThanOrEqualTo(last), reason: 'attempt $attempt');
        last = delay;
      }
    });

    test('sub-millisecond delays are kept', () {
      const policy = RetryPolicy.exponential(
        initialDelay: Duration(microseconds: 500),
        jitter: 0,
      );
      expect(policy.delayForAttempt(2), const Duration(milliseconds: 1));
    });
  });

  group('TrooperMutation', () {
    test(
      'a token cancelled while queued keeps the action from running',
      () async {
        final gate = Completer<void>();
        final ran = <int>[];
        final m = TrooperMutation<int, _IdParam>(
          namespace: 'eg_m',
          action: (p) async {
            ran.add(p.id);
            if (p.id == 1) await gate.future;
            return p.id;
          },
        );
        final first = m.execute(one);
        final token = TrooperCancelToken();
        final second = m.execute(two, cancelToken: token);
        token.cancel();
        gate.complete();
        await first;
        await expectLater(second, throwsA(isA<TrooperCancelledException>()));
        expect(ran, [1]);
        await m.dispose();
      },
    );

    test('a throwing invalidation target does not fail the mutation', () async {
      final uncaught = <Object>[];
      final second = _Target(() {});
      await runZonedGuarded(() async {
        final m = TrooperMutation<int, ()>(
          namespace: 'eg_m',
          action: (_) async => 7,
          invalidateOnSuccess: [_Target(() => throw StateError('bug')), second],
        );
        expect(await m.execute(()), 7);
        expect(m.currentState.dataOrNull, 7);
      }, (e, _) => uncaught.add(e));
      expect(uncaught, [isStateError]);
      expect(second.calls, 1);
    });

    test('dispose with a shared queue drops queued executions', () async {
      final queue = TrooperMutationQueue();
      final gate = Completer<void>();
      unawaited(queue.add(() => gate.future));
      var ran = false;
      final m = TrooperMutation<int, ()>(
        namespace: 'eg_m',
        queue: queue,
        action: (_) async {
          ran = true;
          return 1;
        },
      );
      final result = expectLater(
        m.execute(()),
        throwsA(isA<TrooperCancelledException>()),
      );
      await m.dispose();
      gate.complete();
      await result;
      expect(ran, isFalse);
    });
  });

  group('eager watch', () {
    test('loads again when the screen of a failed query reopens', () async {
      var loads = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'eg_w',
        fetch: (_) async => ++loads == 1 ? throw StateError('down') : loads,
        config: const TrooperConfig.noCache(),
      );
      StreamSubscription<Object> open() =>
          q.watch(initialParameter: (), eager: true).listen((_) {});
      var screen = open();
      await pumpEventQueue();
      expect(q.current().isError, isTrue);

      // A rebuild must not repeat a failing request.
      final rebuilt = open();
      await pumpEventQueue();
      expect(loads, 1);
      await screen.cancel();
      await rebuilt.cancel();

      screen = open();
      await pumpEventQueue();
      expect(q.currentData(), 2);
      await screen.cancel();

      // Without a cache nothing is fresh, so reopening loads once more.
      final (first, second) = (open(), open());
      await pumpEventQueue();
      expect(loads, 3);
      await first.cancel();
      await second.cancel();
      await q.dispose();
    });

    test(
      'LoadMore loads again when the screen of a failed feed reopens',
      () async {
        var loads = 0;
        final pages = QueryTrooper<List<int>, ({() filter, int page})>(
          namespace: 'eg_f',
          fetch: (p) async =>
              ++loads == 1 ? throw StateError('down') : [p.page],
        );
        final feed = LoadMore(
          source: pages,
          initialPageParam: 1,
          nextPageParam: (_, _) => null,
        );
        final screen = feed
            .watch(initialParameter: (), eager: true)
            .listen((_) {});
        await pumpEventQueue();
        await screen.cancel();
        final reopened = feed
            .watch(initialParameter: (), eager: true)
            .listen((_) {});
        await pumpEventQueue();
        expect(feed.currentData()?.items, [1]);
        await reopened.cancel();
        await feed.dispose();
        await pages.dispose();
      },
    );
  });

  test('a retry after a failed refresh keeps the old data visible', () async {
    var loads = 0;
    final q = QueryTrooper<int, ()>(
      namespace: 'eg_r',
      fetch: (_) async => ++loads == 2 ? throw StateError('down') : loads,
    );
    await q.get(());
    await expectLater(q.refresh(()), throwsStateError);
    expect((q.current() as DataError<int>).staleData, 1);
    final retry = q.refresh(());
    await pumpEventQueue(times: 0);
    expect(q.current(), isA<DataRefreshing<int>>());
    expect(await retry, 3);
    await q.dispose();
  });

  group('didChangeDependencies', () {
    test('LocalTrooper keeps what the user entered', () async {
      final t = LocalTrooper<int, ()>(namespace: 'eg_l', initialValue: 1)
        ..set(5, ());
      await t.didChangeDependencies();
      expect(t.current(), isA<DataLoaded<int>>());
      expect(t.currentData(), 5);
      await t.dispose();
    });

    test('KeyedLocalTrooper keeps what the user entered', () async {
      final t = KeyedLocalTrooper<String, int, ()>(
        namespace: 'eg_kl',
        initialValue: 1,
      )..setKey('k', 5, ());
      await t.didChangeDependencies();
      expect(t.currentKeyData('k'), 5);
      await t.dispose();
    });

    test('StreamTrooper reconnects', () async {
      var connects = 0;
      final t = StreamTrooper<int, ()>(
        namespace: 'eg_s',
        streamFactory: (_, _) {
          connects++;
          return StreamController<int>().stream;
        },
      );
      final sub = t.watch(initialParameter: ()).listen((_) {});
      await pumpEventQueue();
      await t.didChangeDependencies();
      await pumpEventQueue();
      expect(connects, 2);
      expect(t.isConnected, isTrue);
      await sub.cancel();
      await t.dispose();
    });
  });

  test(
    'initialize() hydrates a persisted parameterless LocalTrooper',
    () async {
      final storage = _GatedStorage();
      await storage.seed(const QueryKey('eg_l', ()), 'saved');
      final t = LocalTrooper<String, ()>(
        namespace: 'eg_l',
        initialValue: 'x',
        persist: storage.string,
      );
      await t.initialize();
      expect(t.currentData(), 'saved');
      await t.dispose();
    },
  );

  test('KeyedTrooper.clearAll() drops requests in flight', () async {
    final gate = Completer<String>();
    final t = KeyedQueryTrooper<String, String, ()>(
      namespace: 'eg_kq',
      fetch: (_, _) => gate.future,
    );
    final result = t
        .getKey('k', ())
        .then<Object?>((v) => v, onError: (Object e) => e);
    await t.clearAll();
    gate.complete('late');
    expect(await result, isA<TrooperCancelledException>());
    await pumpEventQueue();
    expect(t.activeKeys, isEmpty);
    expect(t.cache.size, 0);
    await t.dispose();
  });

  test('a trooper created while the controller initializes is fine', () async {
    final c = _LazyController();
    c.first;
    final init = Future.sync(c.initialize);
    c.second;
    await init;
    await c.dispose();
  });

  test('equal DataInitial and DataLoading states are symmetric', () {
    // stateOf() returns a DataInitial<Never>, emitInitial() a DataInitial<T>.
    const StatefulData<int> a = DataInitial();
    final StatefulData<int> b = DataInitial<int>();
    expect(a == b, isTrue);
    expect(b == a, isTrue);
    expect(a.hashCode, b.hashCode);
    const StatefulData<int> c = DataLoading();
    final StatefulData<int> d = DataLoading<int>();
    expect(c == d, isTrue);
    expect(d == c, isTrue);
    expect(c.hashCode, d.hashCode);
  });
}

class _Target implements Invalidatable {
  _Target(this.onInvalidate);
  final void Function() onInvalidate;
  int calls = 0;

  @override
  void invalidate() {
    calls++;
    onInvalidate();
  }
}

class _SlowChild with LifecycleAware {
  @override
  Future<void> initialize() => Future<void>.delayed(Duration.zero);
}

class _LazyController extends TrooperController {
  late final first = manage(_SlowChild());
  late final second = manage(_SlowChild());
}
