// How the cost of one operation grows with the number of keys and troopers.
//
// Run: dart compile exe benchmark/scale_benchmark.dart -o /tmp/scale && /tmp/scale
//
// Each scenario runs at n, 2n and 4n. A linear scenario takes about 4 times as
// long at 4n, a quadratic one about 16 times. The table shows the median of
// three runs.
import 'dart:async';
import 'dart:io';

import 'package:trooper/trooper.dart';

typedef Scenario = Future<Duration> Function(int n);

Future<void> main(List<String> args) async {
  final scenarios = <(String, int, Scenario)>[
    ('getAll(n): n different keys at once', 2500, _getAll),
    ('getAll(n) with one watchAll() listener', 500, _getAllWatched),
    ('n updates of one key, n tracked, watchAll()', 1000, _updateOneWatched),
    ('invalidateKeys(n)', 1000, _invalidateKeys),
    ('removeKeys(n) with storage', 250, _removeKeys),
    ('controller with n troopers: create, get, dispose', 1000, _controller),
    ('controller.clearAll(): n troopers, shared cache', 250, _clearAll),
    ('n cache hits on one query', 25000, _cacheHits),
    ('n listeners receive one update', 5000, _fanOut),
  ];
  stdout.writeln(
    '${'scenario'.padRight(50)}${'n'.padLeft(7)}${'n'.padLeft(10)}'
    '${'2n'.padLeft(10)}${'4n'.padLeft(10)}${'4n / n'.padLeft(9)}',
  );
  for (final (name, n, run) in scenarios) {
    await run(n); // warm-up
    final times = [
      for (final size in [n, 2 * n, 4 * n]) await _median(run, size),
    ];
    final growth = times[2].inMicroseconds / times[0].inMicroseconds;
    stdout.writeln(
      '${name.padRight(50)}${'$n'.padLeft(7)}'
      '${times.map((t) => _ms(t).padLeft(10)).join()}'
      '${growth.toStringAsFixed(1).padLeft(9)}',
    );
  }
}

String _ms(Duration d) => '${(d.inMicroseconds / 1000).toStringAsFixed(1)} ms';

Future<Duration> _median(Scenario run, int n) async {
  final times = [for (var i = 0; i < 3; i++) await run(n)]..sort();
  return times[1];
}

Future<Duration> _time(FutureOr<void> Function() body) async {
  final watch = Stopwatch()..start();
  await body();
  return watch.elapsed;
}

KeyedQueryTrooper<int, int, ()> _query({StorageBackend? storage}) =>
    KeyedQueryTrooper(
      namespace: 'scale',
      fetch: (k, _) => Future.delayed(const Duration(milliseconds: 1), () => k),
      codec: TrooperCodec.integer,
      config: TrooperConfig(storage: storage),
    );

List<int> _keys(int n) => List.generate(n, (i) => i);

Future<Duration> _getAll(int n) async {
  final q = _query();
  final time = await _time(() => q.getAll(_keys(n), ()));
  await q.dispose();
  return time;
}

Future<Duration> _getAllWatched(int n) async {
  final q = _query();
  final sub = q.watchAll().listen((_) {});
  final time = await _time(() => q.getAll(_keys(n), ()));
  await sub.cancel();
  await q.dispose();
  return time;
}

Future<Duration> _updateOneWatched(int n) async {
  final q = _query();
  for (final k in _keys(n)) {
    q.setKey(k, k, ());
  }
  final sub = q.watchAll().listen((_) {});
  final time = await _time(() {
    for (var i = 0; i < n; i++) {
      q.setKey(0, -i, ());
    }
  });
  await sub.cancel();
  await q.dispose();
  return time;
}

Future<Duration> _invalidateKeys(int n) async {
  final q = _query();
  for (final k in _keys(n)) {
    q.setKey(k, k, ());
  }
  final time = await _time(() => q.invalidateKeys(_keys(n)));
  await q.dispose();
  return time;
}

Future<Duration> _removeKeys(int n) async {
  final storage = InMemoryStorageBackend();
  final q = _query(storage: storage);
  for (final k in _keys(n)) {
    q.setKey(k, k, ());
  }
  await Future<void>.delayed(Duration.zero);
  final time = await _time(() async {
    await q.removeKeys(_keys(n));
    while (storage.count > 0) {
      await Future<void>.delayed(Duration.zero);
    }
  });
  await q.dispose();
  return time;
}

class _Many extends TrooperController {
  _Many({super.defaultCache});
}

Future<Duration> _controller(int n) => _time(() async {
  final c = _Many();
  final queries = [
    for (final k in _keys(n))
      c.query<int, ()>(namespace: 'q$k', fetch: (_) async => k),
  ];
  await Future.wait(queries.map((q) => q.get(())));
  await c.dispose();
});

Future<Duration> _clearAll(int n) async {
  final c = _Many(defaultCache: CacheStore());
  final queries = [
    for (final k in _keys(n))
      c.query<int, ({int page})>(namespace: 'q$k', fetch: (p) async => p.page),
  ];
  for (final q in queries) {
    for (var page = 0; page < 10; page++) {
      q.set(page, (page: page));
    }
  }
  final time = await _time(c.invalidate);
  await c.dispose();
  return time;
}

Future<Duration> _cacheHits(int n) async {
  final q = QueryTrooper<int, ()>(namespace: 'hit', fetch: (_) async => 1);
  await q.get(());
  final time = await _time(() async {
    for (var i = 0; i < n; i++) {
      await q.get(());
    }
  });
  await q.dispose();
  return time;
}

Future<Duration> _fanOut(int n) async {
  final q = QueryTrooper<int, ()>(namespace: 'fan', fetch: (_) async => 1);
  await q.get(());
  var received = 0;
  final done = Completer<void>();
  final subs = [
    for (var i = 0; i < n; i++)
      q.stream.skipCurrent().listen((_) {
        if (++received == n) done.complete();
      }),
  ];
  final time = await _time(() {
    q.set(2, ());
    return done.future;
  });
  for (final sub in subs) {
    await sub.cancel();
  }
  await q.dispose();
  return time;
}
