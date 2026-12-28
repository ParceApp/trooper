// Checks that disposed or released objects can be garbage-collected.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

/// A payload that is large enough to notice when it leaks.
class _Payload {
  final List<int> bytes = List.filled(1000, 1);
}

/// Allocates until every reference in [refs] is collected or time runs out.
/// Returns how many objects are still alive.
Future<int> _alive(List<WeakReference<Object>> refs) async {
  int alive() => refs.where((r) => r.target != null).length;
  for (var i = 0; i < 200 && alive() > 0; i++) {
    final garbage = [for (var j = 0; j < 200; j++) List.filled(5000, j)];
    if (garbage.length == 1) break; // keeps the allocation alive
    await Future<void>.delayed(Duration.zero);
  }
  return alive();
}

void main() {
  test('E-00 the harness itself notices a leak', () async {
    final kept = [_Payload()];
    expect(await _alive([WeakReference(kept.first)]), 1);
    expect(kept, hasLength(1));
  });

  test('E-01 100 controllers disposed mid-request are collected', () async {
    Future<WeakReference<Object>> cycle() async {
      final c = _Screen();
      c.data.get(()).ignore();
      c.items.getAll([1, 2, 3], ()).ignore();
      final sub = c.data.watch().listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await c.dispose();
      await sub.cancel();
      return WeakReference(c);
    }

    final refs = [for (var i = 0; i < 100; i++) await cycle()];
    await settle();
    expect(await _alive(refs), 0);
  });

  test('E-02 a shared queue keeps nothing of a disposed trooper', () async {
    final queue = TrooperQueryQueue();
    Future<WeakReference<Object>> cycle() async {
      final q = QueryTrooper<_Payload, ()>(
        namespace: 'item',
        // A server that never answers; no timeout is configured.
        fetch: (_) => Completer<_Payload>().future,
        queryQueue: queue,
      );
      q.get(()).ignore();
      await Future<void>.delayed(Duration.zero);
      await q.dispose();
      return WeakReference(q);
    }

    final refs = [for (var i = 0; i < 50; i++) await cycle()];
    final active = queue.activeCount;
    final alive = await _alive(refs);
    await queue.dispose();
    expect(active, 0, reason: 'requests of disposed troopers stay queued');
    expect(alive, 0);
  });

  test('E-03 released keys free their payload with maxEntries', () async {
    final refs = <WeakReference<Object>>[];
    final q = KeyedQueryTrooper<int, _Payload, ()>(
      namespace: 'item',
      fetch: (_, _) async {
        final payload = _Payload();
        refs.add(WeakReference(payload));
        return payload;
      },
      cache: CacheStore(maxEntries: 10),
      releaseUnwatchedKeys: true,
    );
    Future<void> visit(int key) async {
      final sub = q.watchKey(key, initialParameter: (), eager: true);
      await sub.firstWhere((s) => s.isLoaded);
    }

    for (var key = 0; key < 500; key++) {
      await visit(key);
    }
    await settle();
    final alive = await _alive(refs);
    final (tracked, params) = (q.count, q.cache.size);
    await q.dispose();
    expect(refs, hasLength(500));
    expect(tracked, 0);
    expect(params, 10);
    expect(alive, lessThanOrEqualTo(10));
  });

  test(
    'E-04 cancelled watchers are collected while the source lives',
    () async {
      final q = QueryTrooper<int, ()>(namespace: 'n', fetch: (_) async => 1);
      Future<WeakReference<Object>> cycle() async {
        final widget = _Payload();
        final sub = q.watch().listen((_) => widget.bytes.length);
        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        return WeakReference(widget);
      }

      final refs = [for (var i = 0; i < 200; i++) await cycle()];
      final alive = await _alive(refs);
      await q.dispose();
      expect(alive, 0);
    },
  );

  test('E-05 cancel tokens keep no listener after the request', () async {
    final token = TrooperCancelToken();
    Future<WeakReference<Object>> cycle() async {
      final client = _Payload();
      final remove = token.onCancel(() => client.bytes.length);
      await Future<void>.delayed(Duration.zero);
      remove();
      return WeakReference(client);
    }

    final refs = [for (var i = 0; i < 50; i++) await cycle()];
    expect(await _alive(refs), 0);
    expect(token.isCancelled, isFalse);
  });
}

class _Screen extends TrooperController {
  late final data = query<_Payload, ()>(
    namespace: 'data',
    fetch: (_) => Future.delayed(const Duration(milliseconds: 5), _Payload.new),
  );
  late final items = keyedQuery<int, _Payload, ()>(
    namespace: 'items',
    fetch: (_, _) =>
        Future.delayed(const Duration(milliseconds: 5), _Payload.new),
  );
}
