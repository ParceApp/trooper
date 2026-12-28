// Adversarial tests for QueryTrooper, KeyedQueryTrooper and the query queue.
// Each test asserts the documented or expected behavior and carries the ID
// used in the findings report.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  group('stale data across parameters', () {
    test('Q-01 refresh(b) does not show data of a as DataRefreshing', () async {
      final gate = Completer<String>();
      final q = QueryTrooper<String, ({int id})>(
        namespace: 'user',
        fetch: (p) => p.id == 1 ? Future.value('user-1') : gate.future,
      );
      await q.get((id: 1));
      final pending = q.refresh((id: 2));
      await settle();
      final shown = q.currentData();
      gate.complete('user-2');
      await pending;
      await q.dispose();
      expect(shown, isNot('user-1'), reason: 'user 1 is shown for user 2');
    });

    test(
      'Q-02 a failed get(b) does not carry data of a as staleData',
      () async {
        final q = QueryTrooper<String, ({int id})>(
          namespace: 'user',
          fetch: (p) async =>
              p.id == 1 ? 'user-1' : throw StateError('offline'),
        );
        await q.get((id: 1));
        await q.get((id: 2)).then<void>((_) {}, onError: (_) {});
        final state = q.current();
        await q.dispose();
        expect((state as DataError<String>).staleData, isNull);
      },
    );

    test('Q-03 switching a, b, a serves a from the fresh cache', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ({int id})>(
        namespace: 'user',
        fetch: (p) async {
          fetches++;
          return p.id;
        },
      );
      await q.get((id: 1));
      await q.get((id: 2));
      await q.get((id: 1));
      await q.dispose();
      expect(fetches, 2, reason: 'both entries are fresh for one minute');
    });

    test(
      'Q-04 forward: onData never pairs data of b with parameter a',
      () async {
        final pairs = <String>[];
        final q = QueryTrooper<String, ({int id})>(
          namespace: 'user',
          fetch: (p) async {
            await Future<void>.delayed(const Duration(milliseconds: 5));
            return 'user-${p.id}';
          },
          sideEffects: TrooperSideEffects(
            onData: (data, p) => pairs.add('${p.id}:$data'),
          ),
        );
        await Future.wait([q.get((id: 1)), q.get((id: 2))]);
        await q.dispose();
        expect(pairs, isNot(contains('1:user-2')));
      },
    );
  });

  group('L2 read races', () {
    test('Q-05 dispose during an L2 read keeps the persisted entry', () async {
      final storage = GatedStorage()
        ..seed(const QueryKey('user', ()), 'stored')
        ..readGate = Completer<void>();
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'network',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      final pending = q.get(()).then<void>((_) {}, onError: (_) {});
      await settle();
      await q.dispose();
      storage.readGate!.complete();
      await pending;
      await settle();
      expect(storage.data, isNotEmpty, reason: 'valid entry was deleted');
    });

    test('Q-06 a slow L2 read of a does not replace newer data of b', () async {
      final storage = _SlowKey(slow: 'id%3A%201');
      storage
        ..seed(const QueryKey('user', (id: 1)), 'stored-1')
        ..seed(const QueryKey('user', (id: 2)), 'stored-2');
      final q = QueryTrooper<String, ({int id})>(
        namespace: 'user',
        fetch: (p) async => 'network-${p.id}',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      final first = q.get((id: 1));
      q.set('newer-2', (id: 2));
      storage.gate.complete();
      await first;
      await settle();
      final shown = q.currentData();
      await q.dispose();
      expect(shown, endsWith('-2'));
    });

    test(
      'Q-07 invalidate during an L2 read does not restore old data',
      () async {
        final storage = GatedStorage()
          ..seed(const QueryKey('user', ()), 'before-logout')
          ..readGate = Completer<void>();
        final q = QueryTrooper<String, ()>(
          namespace: 'user',
          fetch: (_) async => 'network',
          codec: TrooperCodec.string,
          config: TrooperConfig(storage: storage),
        );
        final pending = q.get(());
        await settle();
        q.invalidate();
        storage.readGate!.complete();
        final result = await pending.then((v) => v, onError: (_) => 'error');
        await settle();
        final shown = q.currentData();
        await q.dispose();
        expect(shown, isNot('before-logout'));
        expect(result, isNot('before-logout'));
      },
    );

    test('Q-08 set() during an L2 read is not overwritten', () async {
      final storage = GatedStorage()
        ..seed(const QueryKey('user', ()), 'stored')
        ..readGate = Completer<void>();
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'network',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      final pending = q.get(());
      await settle();
      q.set('optimistic', ());
      storage.readGate!.complete();
      await pending;
      await settle();
      final shown = q.currentData();
      await q.dispose();
      expect(shown, 'optimistic');
    });

    test('Q-09 timeout also covers a storage read that never ends', () async {
      final storage = GatedStorage()..readGate = Completer<void>();
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'network',
        codec: TrooperCodec.string,
        config: TrooperConfig(
          storage: storage,
          timeout: const Duration(milliseconds: 20),
        ),
      );
      await mustFinish(
        q.get(()).then<void>((_) {}, onError: (_) {}),
        'get() waits for a stuck storage backend',
      );
      await q.dispose();
    });
  });

  group('optimistic updates', () {
    test('Q-21 a response requested before set() does not undo it', () async {
      final gate = Completer<String>();
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) => gate.future,
      );
      final pending = q.get(());
      await settle();
      q.set('new name', ()); // optimistic update by a mutation
      gate.complete('old name'); // the server answered before the mutation
      await pending;
      await settle();
      final shown = q.currentData();
      await q.dispose();
      expect(shown, 'new name');
    });
  });

  group('purge and writes', () {
    test('P-01 a write still running at logout does not survive it', () async {
      final storage = GatedStorage()..writeGate = Completer<void>();
      final q = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'secret',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      await q.get(()); // starts the L2 write
      q.invalidate(); // logout
      await settle();
      storage.writeGate!.complete();
      await settle();
      await q.dispose();
      expect(storage.data, isEmpty, reason: 'user data is back after logout');
    }, skip: 'Needs the storage changes of the codec work');

    test('P-02 the last set() wins in storage with a slow backend', () async {
      final storage = _ReorderingStorage();
      final t = LocalTrooper<String>(
        namespace: 'theme',
        initialValue: 'system',
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      t
        ..set('light') // slow write
        ..set('dark'); // fast write
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final stored = StorageEnvelope.decode(storage.data.values.single).payload;
      await t.dispose();
      expect(stored, 'dark');
    }, skip: 'Needs the storage changes of the codec work');

    test('P-03 100 coalesced callers write to L2 once', () async {
      final storage = GatedStorage();
      var onData = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'user',
        fetch: (_) async => 1,
        codec: TrooperCodec.integer,
        config: TrooperConfig(storage: storage),
        sideEffects: TrooperSideEffects(onData: (_, _) => onData++),
      );
      await Future.wait([for (var i = 0; i < 100; i++) q.get(())]);
      await settle();
      await q.dispose();
      expect((storage.writes, onData), (1, 1));
    });

    test('P-04 different string parameters never share a storage key', () {
      const a = QueryKey('search', ('a, b', 'c'));
      const b = QueryKey('search', ('a', 'b, c'));
      expect(a == b, isFalse);
      expect(a.storageKey, isNot(b.storageKey));
    }, skip: 'Needs the storage changes of the codec work');
  });

  group('cancellation and dispose', () {
    test('Q-10 a timeout cancels the token of the request', () async {
      late TrooperCancelToken token;
      final q = QueryTrooper<int, ()>.cancellable(
        namespace: 'slow',
        fetch: (_, t) {
          token = t;
          return Completer<int>().future;
        },
        config: const TrooperConfig(timeout: Duration(milliseconds: 10)),
      );
      await expectLater(q.get(()), throwsA(isA<TrooperTimeoutException>()));
      final cancelled = token.isCancelled;
      await q.dispose();
      expect(cancelled, isTrue, reason: 'the HTTP call keeps running');
    });

    test('Q-11 dispose cancels the request on a shared queue', () async {
      late TrooperCancelToken token;
      final queue = TrooperQueryQueue();
      final q = QueryTrooper<int, ()>.cancellable(
        namespace: 'slow',
        fetch: (_, t) {
          token = t;
          return Completer<int>().future;
        },
        queryQueue: queue,
      );
      q.get(()).ignore();
      await settle();
      await q.dispose();
      final cancelled = token.isCancelled;
      await queue.dispose();
      expect(cancelled, isTrue);
    });

    test('Q-12 a cancelled first load does not stay in DataLoading', () async {
      final q = QueryTrooper<int, ()>(
        namespace: 'slow',
        fetch: (_) => Completer<int>().future,
      );
      final pending = q.get(()).then<void>((_) {}, onError: (_) {});
      await settle();
      q.queryQueue.cancelAll();
      await pending;
      final state = q.current();
      await q.dispose();
      expect(state, isNot(isA<DataLoading<int>>()));
    });

    test('Q-13 a retryWhen that throws does not hang the caller', () async {
      final q = QueryTrooper<int, ()>(
        namespace: 'retry',
        fetch: (_) async => throw const FormatException('server'),
        config: TrooperConfig(
          retryPolicy: RetryPolicy(retryWhen: (e) => (e as dynamic).code == 5),
        ),
      );
      // Reporting the broken callback as an uncaught error is fine.
      await uncaughtErrorsOf(
        () => mustFinish(
          q.get(()).then<void>((_) {}, onError: (_) {}),
          'get() after a throwing retryWhen',
        ),
      );
      await q.dispose();
    });

    test(
      'Q-14 dispose finishes while a skipCurrent() listener is paused',
      () async {
        final q = QueryTrooper<int, ()>(namespace: 'q', fetch: (_) async => 1);
        final sub = q.stream.skipCurrent().listen((_) {})..pause();
        await mustFinish(q.dispose(), 'dispose() with a paused subscription');
        await sub.cancel();
      },
    );
  });

  group('keyed', () {
    test('Q-15 clear drops a request that is still running', () async {
      final gate = Completer<String>();
      final storage = GatedStorage();
      final q = KeyedQueryTrooper<int, String, ()>(
        namespace: 'orders',
        fetch: (_, _) => gate.future,
        codec: TrooperCodec.string,
        config: TrooperConfig(storage: storage),
      );
      q.getKey(1, ()).ignore();
      await settle();
      await q.clear();
      gate.complete('orders of the old user');
      await settle();
      final (states, stored) = (q.currentDataMap, storage.data);
      await q.dispose();
      expect(states, isEmpty);
      expect(stored, isEmpty);
    });

    test('Q-16 getMany returns data with releaseUnwatchedKeys', () async {
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'orders',
        fetch: (k, _) async {
          await Future<void>.delayed(Duration(milliseconds: k));
          return k;
        },
        releaseUnwatchedKeys: true,
      );
      final states = await q.getMany([1, 20], ());
      await q.dispose();
      expect(states[1], isA<DataLoaded<int>>());
      expect(states[20], isA<DataLoaded<int>>());
    });

    test('Q-17 refresh(()) returns the reloaded collection', () async {
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'orders',
        fetch: (k, _) async => k,
      );
      await q.getAll([1, 2, 3], ());
      final refreshed = await q.refresh(());
      await q.dispose();
      expect(refreshed, {1: 1, 2: 2, 3: 3});
    });

    test(
      'Q-18 reading accessor.stream does not track a key for good',
      () async {
        final q = KeyedQueryTrooper<int, int, ()>(
          namespace: 'orders',
          fetch: (k, _) async => k,
          releaseUnwatchedKeys: true,
        );
        for (var i = 0; i < 1000; i++) {
          q[i].stream.isLoaded;
        }
        await settle();
        final tracked = q.count;
        await q.dispose();
        expect(tracked, 0);
      },
    );

    test('Q-19 transformRequestResult runs for keyed queries', () async {
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'orders',
        fetch: (k, _) async => k,
        sideEffects: KeyedTrooperSideEffects(
          transformRequestResult: (_, data, _) => data * 10,
        ),
      );
      final value = await q.getKey(1, ());
      await q.dispose();
      expect(value, 10);
    });

    // Q-20 (onCacheExpired is never called) is gone: the hook is removed.
  });

  group('invalidate marks data as outdated', () {
    test('Q-22 a watched query keeps its data while it reloads', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async => ++fetches,
      );
      final seen = <StatefulData<int>>[];
      final sub = q.watch(initialParameter: (), eager: true).listen(seen.add);
      await settle();
      seen.clear();
      q.invalidate();
      await settle();
      await sub.cancel();
      await q.dispose();
      expect(seen.map((s) => s.dataOrNull), [1, 2]);
      expect(seen.first, isA<DataRefreshing<int>>());
    });

    test('Q-23 a failed reload keeps the old data as staleData', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async =>
            ++fetches == 1 ? 1 : throw StateError('server is down'),
      );
      final sub = q.watch(initialParameter: (), eager: true).listen((_) {});
      await settle();
      q.invalidate();
      await settle();
      final state = q.current();
      await sub.cancel();
      await q.dispose();
      expect((state as DataError<int>).staleData, 1);
    });

    for (final (name, reload) in [
      ('an expired read', (QueryTrooper<int, ()> q) async => q.get(())),
      ('refresh()', (QueryTrooper<int, ()> q) async => q.refresh(())),
      ('invalidate()', (QueryTrooper<int, ()> q) async => q.invalidate()),
    ]) {
      test('Q-23b discardStaleOnRefresh hides the old data when $name '
          'fails', () async {
        var fetches = 0;
        final q = QueryTrooper<int, ()>(
          namespace: 'orders',
          config: const TrooperConfig(
            timeToLive: Duration(milliseconds: 5),
            stalePolicy: StalePolicy.discardStaleOnRefresh,
          ),
          fetch: (_) async =>
              ++fetches == 1 ? 1 : throw StateError('server is down'),
        );
        final sub = q.watch(initialParameter: (), eager: true).listen((_) {});
        await settle();
        expect(q.current().dataOrNull, 1);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await reload(q).then<void>((_) {}, onError: (_) {});
        await settle();

        final state = q.current();
        await sub.cancel();
        await q.dispose();
        expect(fetches, 2);
        expect((state as DataError<int>).staleData, isNull);
      });
    }

    test('Q-23c discardStaleOnRefresh keeps data that arrived during the '
        'failed request', () async {
      final response = Completer<int>();
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        config: const TrooperConfig(
          stalePolicy: StalePolicy.discardStaleOnRefresh,
        ),
        fetch: (_) => response.future,
      );
      final request = q.get(());
      await settle();
      q.set(2, ());
      response.completeError(StateError('server is down'));
      await request.then<void>((_) {}, onError: (_) {});
      await settle();
      final state = q.current();
      await q.dispose();
      final shown = state is DataError<int>
          ? state.staleData
          : state.dataOrNull;
      expect(shown, 2);
    });

    test('Q-24 an unwatched query does not reload on its own', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async => ++fetches,
      );
      await q.get(());
      q.invalidate();
      await settle();
      final idle = fetches;
      final next = await q.get(());
      await q.dispose();
      expect(idle, 1);
      expect(next, 2);
    });

    test('Q-25 invalidating three times reloads once', () async {
      var fetches = 0;
      final q = QueryTrooper<int, ()>(
        namespace: 'orders',
        fetch: (_) async => ++fetches,
      );
      final sub = q.watch(initialParameter: (), eager: true).listen((_) {});
      await settle();
      q
        ..invalidate()
        ..invalidate()
        ..invalidate();
      await settle();
      await sub.cancel();
      await q.dispose();
      expect(fetches, 2);
    });

    test('Q-26 clear() at logout does not load again', () async {
      final c = _Session();
      final sub = c.profile
          .watch(initialParameter: (), eager: true)
          .listen((_) {});
      await settle();
      c.clear();
      await settle();
      final state = c.profile.current();
      final fetches = c.fetches;
      await sub.cancel();
      await c.dispose();
      expect(fetches, 1, reason: 'the old user is loaded again');
      expect(state.dataOrNull, isNull);
    });
  });
}

class _Session extends TrooperController {
  int fetches = 0;
  late final profile = query<String, ()>(
    namespace: 'profile',
    fetch: (_) async => 'user ${++fetches}',
  );
}

/// Holds back reads of storage keys that contain [slow].
class _SlowKey extends GatedStorage {
  _SlowKey({required this.slow});
  final String slow;
  final Completer<void> gate = Completer<void>();

  @override
  Future<String?> read(String key) async {
    final value = data[key];
    if (key.contains(slow)) await gate.future;
    return value;
  }
}

/// Finishes the first write last, like a file backend without a write lock.
class _ReorderingStorage extends GatedStorage {
  @override
  Future<void> write(String key, String value) async {
    final delay = writes++ == 0 ? 30 : 1;
    await Future<void>.delayed(Duration(milliseconds: delay));
    data[key] = value;
  }
}
