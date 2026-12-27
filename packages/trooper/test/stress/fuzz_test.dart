// Randomized load tests. Every seed plays a random sequence of operations with
// random latencies and failures, waits until everything is idle, and then
// checks invariants that must hold for every interleaving.
//
// More seeds: TROOPER_FUZZ_SEEDS=5000 dart test test/stress/fuzz_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

final int _seeds = int.parse(
  Platform.environment['TROOPER_FUZZ_SEEDS'] ?? '200',
);

void main() {
  for (final policy in QueryConflictPolicy.values) {
    test('G-01 keyed query ends idle and current, ${policy.name}', () {
      for (var seed = 0; seed < _seeds; seed++) {
        _runKeyed(seed, policy);
      }
    });
  }

  test('G-05 screen and storage agree with a slow L2 backend', () {
    for (var seed = 0; seed < _seeds; seed++) {
      _runStorage(seed);
    }
  });

  test('G-02 parameters, failures and retries: no hang, no leftovers', () {
    for (var seed = 0; seed < _seeds; seed++) {
      _runParameters(seed);
    }
  });

  test('G-03 controllers disposed at random moments end cleanly', () async {
    // Real time: StreamSubscription.cancel() completes in the root zone, which
    // fake_async does not drive. Batches of 200 seeds run at once.
    final errors = <Object>[];
    final hanging = <int>[];
    Future<void> run(int seed) => _runDispose(
      seed,
    ).timeout(const Duration(seconds: 10), onTimeout: () => hanging.add(seed));
    await runZonedGuarded(() async {
      for (var first = 0; first < _seeds; first += 200) {
        final last = min(first + 200, _seeds);
        await Future.wait([for (var s = first; s < last; s++) run(s)]);
      }
    }, (error, _) => errors.add(error));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(hanging, isEmpty, reason: 'dispose() hangs for these seeds');
    expect(errors, isEmpty, reason: 'uncaught errors after dispose()');
  }, timeout: const Timeout.factor(10));

  test('G-04 mutations run in order and one at a time under load', () {
    for (var seed = 0; seed < _seeds; seed++) {
      _runMutations(seed);
    }
  });
}

/// Runs [body] in fake time and fails if an error stays unhandled.
void _simulate(int seed, void Function(FakeAsync async, Random random) body) {
  final errors = <Object>[];
  runZonedGuarded(() {
    fakeAsync((async) => body(async, Random(seed)));
  }, (error, _) => errors.add(error));
  expect(errors, isEmpty, reason: 'uncaught errors with seed $seed');
}

void _runKeyed(int seed, QueryConflictPolicy policy) => _simulate(seed, (
  async,
  random,
) {
  // The server value grows with every read, so a higher value is newer.
  var server = 0;
  final open = <Future<void>>{};
  final lastIssued = <int, int>{};
  final q = KeyedQueryTrooper<int, int, ()>(
    namespace: 'fuzz',
    fetch: (key, _) {
      final value = ++server;
      lastIssued[key] = value;
      return Future.delayed(
        Duration(milliseconds: random.nextInt(50)),
        () => value,
      );
    },
    config: TrooperConfig(conflictPolicy: policy),
  );
  final sub = q.watchAll().listen((_) {});
  void track(Future<Object?> f) {
    late final Future<void> tracked;
    tracked = f
        .then<void>(
          (_) {},
          onError: (Object e) {
            if (e is! TrooperCancelledException) throw e;
          },
        )
        .whenComplete(() => open.remove(tracked));
    open.add(tracked);
  }

  final cleared = <int>{};
  for (var i = 0; i < 60; i++) {
    final key = random.nextInt(4);
    switch (random.nextInt(6)) {
      case 0 || 1:
        track(q.getKey(key, ()));
        cleared.remove(key);
      case 2 || 3:
        track(q.refreshKey(key, ()));
        cleared.remove(key);
      case 4:
        q.invalidateKey(key);
        cleared.add(key);
      default:
        q.removeKey(key).ignore();
        cleared.add(key);
    }
    async.elapse(Duration(milliseconds: random.nextInt(15)));
  }
  async.elapse(const Duration(seconds: 1));

  expect(open, isEmpty, reason: 'a caller hangs with seed $seed');
  expect(q.queryQueue.activeCount, 0, reason: 'seed $seed');
  for (final key in lastIssued.keys) {
    final state = q.currentKey(key);
    if (cleared.contains(key)) {
      expect(state, isA<DataInitial<int>>(), reason: 'seed $seed key $key');
    } else {
      expect(state.isLoading, isFalse, reason: 'seed $seed key $key');
      expect(state.dataOrNull, lastIssued[key], reason: 'seed $seed key $key');
    }
  }
  sub.cancel().ignore();
  q.dispose().ignore();
  async.flushMicrotasks();
  expect(async.pendingTimers, isEmpty, reason: 'timer left, seed $seed');
});

void _runParameters(int seed) => _simulate(seed, (async, random) {
  var hanging = 0;
  final q = QueryTrooper<int, ({int id})>(
    namespace: 'fuzz',
    fetch: (p) => Future.delayed(
      Duration(milliseconds: random.nextInt(80)),
      () => random.nextInt(3) == 0 ? throw StateError('server') : p.id,
    ),
    config: TrooperConfig(
      timeout: const Duration(milliseconds: 60),
      retryPolicy: const RetryPolicy(
        maxRetries: 2,
        delay: Duration(milliseconds: 10),
      ),
      conflictPolicy: QueryConflictPolicy
          .values[random.nextInt(QueryConflictPolicy.values.length)],
    ),
  );
  int? last;
  for (var i = 0; i < 40; i++) {
    final id = random.nextInt(5);
    last = id;
    hanging++;
    q
        .get((id: id), forceRefresh: random.nextBool())
        .then<void>((_) {}, onError: (_) {})
        .whenComplete(() => hanging--)
        .ignore();
    async.elapse(Duration(milliseconds: random.nextInt(30)));
  }
  async.elapse(const Duration(seconds: 2));
  expect(hanging, 0, reason: 'a caller hangs with seed $seed');
  expect(q.queryQueue.activeCount, 0, reason: 'seed $seed');
  final state = q.current();
  expect(state.isLoading, isFalse, reason: '$state with seed $seed');
  if (state.isLoaded) {
    expect(state.dataOrNull, last, reason: 'data of another id, seed $seed');
  }
  q.dispose().ignore();
  async.flushMicrotasks();
  expect(async.pendingTimers, isEmpty, reason: 'timer left, seed $seed');
});

class _Mixed extends TrooperController {
  _Mixed(this.random);
  final Random random;

  Future<int> _load() => Future.delayed(
    Duration(milliseconds: random.nextInt(40)),
    () => random.nextInt(4) == 0 ? throw StateError('server') : 1,
  );

  late final user = query<int, ()>(namespace: 'user', fetch: (_) => _load());
  late final orders = keyedQuery<int, int, ()>(
    namespace: 'orders',
    fetch: (_, _) => _load(),
  );
  late final ticker = stream<int, ()>(
    namespace: 'ticker',
    streamFactory: (_, _) =>
        Stream.periodic(const Duration(milliseconds: 7), (i) => i),
  );
  late final tab = local<int, ()>(namespace: 'tab', initialValue: 0);
  late final save = mutation<int, ()>(
    namespace: 'save',
    action: (_) => _load(),
    invalidateOnSuccess: [this],
  );
}

Future<void> _runDispose(int seed) async {
  final random = Random(seed);
  final c = _Mixed(random);
  final subs = <StreamSubscription<Object?>>[];
  final steps = random.nextInt(25);
  for (var i = 0; i < steps; i++) {
    switch (random.nextInt(8)) {
      case 0:
        c.user.get(()).ignore();
      case 1:
        c.orders.getAll([1, 2, 3], ()).ignore();
      case 2:
        subs.add(c.ticker.watch(initialParameter: ()).listen((_) {}));
      case 3:
        c.tab.set(i, ());
      case 4:
        c.save(()).ignore();
      case 5:
        subs.add(c.orders.watchAll().listen((_) {}));
      case 6 when subs.isNotEmpty:
        subs.removeAt(random.nextInt(subs.length)).cancel().ignore();
      default:
        c.invalidate();
    }
    await Future<void>.delayed(Duration(milliseconds: random.nextInt(20)));
  }
  await c.dispose();
}

void _runMutations(int seed) => _simulate(seed, (async, random) {
  final started = <int>[];
  var running = 0;
  final m = TrooperMutation<int, ({int id})>(
    namespace: 'save',
    action: (p) async {
      expect(++running, 1, reason: 'two at once with seed $seed');
      started.add(p.id);
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(20)));
      running--;
      return random.nextInt(3) == 0 ? throw StateError('server') : p.id;
    },
  );
  for (var i = 0; i < 50; i++) {
    m((id: i)).ignore();
    if (random.nextBool()) {
      async.elapse(Duration(milliseconds: random.nextInt(10)));
    }
  }
  async.elapse(const Duration(seconds: 5));
  expect(started, List.generate(50, (i) => i), reason: 'seed $seed');
  expect(m.queue.pendingCount, 0);
  expect(m.currentState.isLoading, isFalse);
});

/// Storage with a random latency per call. Calls for one key keep their order,
/// so every failure is one of the trooper and not of the backend.
class _SlowStorage implements StorageBackend {
  _SlowStorage(this.random);
  final Random random;
  final Map<String, String> data = {};
  Future<void> _tail = Future.value();

  Future<R> _later<R>(R Function() run) {
    final result = _tail.then(
      (_) => Future.delayed(Duration(milliseconds: random.nextInt(8)), run),
    );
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

void _runStorage(int seed) => _simulate(seed, (async, random) {
  var server = 0;
  final storage = _SlowStorage(random);
  final q = QueryTrooper<int, ()>(
    namespace: 'fuzz',
    fetch: (_) {
      final value = ++server;
      return Future.delayed(
        Duration(milliseconds: random.nextInt(20)),
        () => value,
      );
    },
    codec: TrooperCodec.integer,
    config: TrooperConfig(storage: storage),
  );
  final log = <String>[];
  int? newest; // newest value the caller set, or null after invalidate()
  for (var i = 0; i < 15; i++) {
    switch (random.nextInt(5)) {
      case 0 || 1:
        log.add('get');
        q.get(()).ignore();
      case 2:
        log.add('refresh');
        q.refresh(()).ignore();
      case 3:
        newest = ++server;
        log.add('set $newest');
        q.set(newest, ());
      default:
        log.add('invalidate');
        newest = null;
        q.invalidate();
    }
    async.elapse(Duration(milliseconds: random.nextInt(25)));
  }
  async.elapse(const Duration(seconds: 5));
  final reason = 'seed $seed: $log';
  final shown = q.currentData();
  final stored = storage.data.isEmpty
      ? null
      : int.parse(StorageEnvelope.decode(storage.data.values.single).payload);
  expect(q.current().isLoading, isFalse, reason: reason);
  expect(stored, shown, reason: reason);
  if (newest != null) {
    expect(shown, greaterThanOrEqualTo(newest), reason: reason);
  }
  q.dispose().ignore();
  async.flushMicrotasks();
});
