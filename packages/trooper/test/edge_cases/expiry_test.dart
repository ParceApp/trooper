import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

const ttl = Duration(minutes: 5);
const second = Duration(seconds: 1);

/// Until 20 seconds before the end, with a margin for the real clock.
const untilLead = Duration(minutes: 4, seconds: 39);

void main() {
  late int requests;
  late Duration duration;
  late bool isOffline;
  late List<String> expired;

  setUp(() {
    requests = 0;
    duration = second;
    isOffline = false;
    expired = [];
  });

  QueryTrooper<int, ({int id})> build({
    Duration? lead = const Duration(seconds: 20),
    StalePolicy stalePolicy = StalePolicy.keepStaleWhileRevalidate,
    void Function(int, ({int id}))? onExpired,
    bool refetchOnResume = true,
  }) => QueryTrooper(
    namespace: 'offer',
    config: TrooperConfig(
      timeToLive: ttl,
      refetchBeforeExpiry: lead,
      stalePolicy: stalePolicy,
      refetchOnResume: refetchOnResume,
    ),
    sideEffects: TrooperSideEffects(
      onExpired: onExpired ?? (data, p) => expired.add('$data for ${p.id}'),
    ),
    fetch: (_) async {
      final value = ++requests;
      await Future<void>.delayed(duration);
      return isOffline ? throw StateError('offline') : value;
    },
  );

  /// Watches [query] from the moment its first response has arrived.
  StreamSubscription<void> watch(
    FakeAsync async,
    QueryTrooper<int, ({int id})> query,
  ) {
    final subscription = query
        .watch(initialParameter: (id: 7), eager: true)
        .listen((_) {});
    async.elapse(second);
    expect(query.currentData(), 1);
    return subscription;
  }

  group('refetchBeforeExpiry', () {
    test('loads again before the data expires, and again after that', () {
      fakeAsync((async) {
        final query = build();
        watch(async, query);
        duration = second * 5;
        async.elapse(untilLead);
        expect(requests, 1);
        async.elapse(second * 2);
        expect(requests, 2);
        expect(query.current(), isA<DataRefreshing<int>>());
        async.elapse(second * 5);
        expect(query.currentData(), 2);
        expect(expired, isEmpty, reason: 'new data came in time');
        async.elapse(ttl);
        expect(requests, 3);
        query.dispose();
      });
    });

    test('a request that takes longer keeps expired data if wanted', () {
      fakeAsync((async) {
        final query = build();
        watch(async, query);
        duration = second * 60;
        async.elapse(ttl - second);
        expect(requests, 2);
        expect(expired, isEmpty);
        async.elapse(second * 2);
        expect(expired, ['1 for 7']);
        expect(query.current(), isA<DataRefreshing<int>>());
        expect(query.currentData(), 1);
        async.elapse(second * 60);
        expect(query.currentData(), 2);
        expect(requests, 2, reason: 'one request, although it took longer');
        expect(expired, hasLength(1));
        query.dispose();
      });
    });

    test('a request that takes longer hides expired data if unwanted', () {
      fakeAsync((async) {
        final query = build(stalePolicy: StalePolicy.discardStaleOnRefresh);
        watch(async, query);
        duration = second * 60;
        async.elapse(ttl - second);
        expect(query.current(), isA<DataRefreshing<int>>());
        expect(query.currentData(), 1, reason: 'not expired yet');
        async.elapse(second * 2);
        expect(query.current(), isA<DataLoading<int>>());
        expect(expired, ['1 for 7']);
        isOffline = true;
        async.elapse(second * 60);
        expect((query.current() as DataError<int>).staleData, isNull);
        query.dispose();
      });
    });

    test('data next to an error leaves when it expires if unwanted', () {
      fakeAsync((async) {
        final query = build(stalePolicy: StalePolicy.discardStaleOnRefresh);
        watch(async, query);
        isOffline = true;
        async.elapse(ttl - second * 5);
        expect((query.current() as DataError<int>).staleData, 1);
        async.elapse(second * 6);
        expect((query.current() as DataError<int>).staleData, isNull);
        query.dispose();
      });
    });

    test('does not ask a failing source again and again', () {
      fakeAsync((async) {
        final query = build();
        watch(async, query);
        isOffline = true;
        async.elapse(ttl * 10);
        expect(requests, 2);
        expect(expired, ['1 for 7']);
        isOffline = false;
        query.recover();
        async.elapse(second);
        expect(query.currentData(), 3);
        async.elapse(ttl);
        expect(requests, 4, reason: 'works again after a success');
        query.dispose();
      });
    });

    test('with a lead of zero loads once when the data expires', () {
      fakeAsync((async) {
        final query = build(lead: Duration.zero);
        watch(async, query);
        async.elapse(ttl - second * 2);
        expect(requests, 1);
        async.elapse(second * 3);
        expect(requests, 2);
        expect(expired, ['1 for 7']);
        query.dispose();
      });
    });

    test('does nothing while nobody watches', () {
      fakeAsync((async) {
        final query = build();
        final subscription = watch(async, query);
        subscription.cancel();
        async.elapse(ttl * 3);
        expect(requests, 1);
        expect(expired, isEmpty);
        expect(async.pendingTimers, isEmpty);
        query.stream.listen((_) {});
        async.elapse(second * 2);
        expect(requests, 1, reason: 'the real clock has not moved');
        query.dispose();
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('does nothing while paused, and does not replace set()', () {
      fakeAsync((async) {
        final query = build();
        watch(async, query);
        query.pause();
        async.elapse(ttl * 3);
        expect(requests, 1);
        query.resume();
        query.set(9, (id: 7));
        async.elapse(ttl * 3);
        expect(requests, 1);
        expect(query.currentData(), 9);
        expect(expired, ['9 for 7']);
        query.dispose();
      });
    });

    test('stops after clear() and dispose()', () {
      fakeAsync((async) {
        final query = build();
        watch(async, query);
        query.clear();
        async.elapse(ttl * 2);
        expect(requests, 1);
        expect(expired, isEmpty);
        query.trigger((id: 7));
        async.elapse(second * 2);
        query.dispose();
        async.elapse(ttl * 2);
        expect(requests, 2);
      });
    });

    test('is off by default', () {
      fakeAsync((async) {
        final query = QueryTrooper<int, ()>(
          namespace: 'q',
          fetch: (_) async => ++requests,
        );
        query.watch(initialParameter: (), eager: true).listen((_) {});
        async.elapse(const Duration(hours: 1));
        expect(requests, 1);
        expect(async.pendingTimers, isEmpty);
        query.dispose();
      });
    });

    test('must be shorter than timeToLive', () {
      for (final lead in [ttl, ttl * 2, -second]) {
        expect(
          () => build(lead: lead),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.toString(),
              'message',
              contains('refetchBeforeExpiry'),
            ),
          ),
        );
      }
    });

    test('works for a time to live beyond the longest web timer', () {
      fakeAsync((async) {
        final query = QueryTrooper<int, ()>(
          namespace: 'q',
          config: const TrooperConfig(
            timeToLive: Duration(days: 60),
            refetchBeforeExpiry: Duration(days: 1),
          ),
          fetch: (_) async => ++requests,
        );
        query.watch(initialParameter: (), eager: true).listen((_) {});
        async.elapse(second);
        expect(
          async.pendingTimers.single.duration,
          lessThanOrEqualTo(const Duration(days: 1)),
        );
        query.dispose();
      });
    });
  });

  group('onExpired', () {
    test('may load again itself', () {
      fakeAsync((async) {
        late final QueryTrooper<int, ({int id})> query;
        query = build(
          lead: null,
          onExpired: (_, p) => query.refresh(p).ignore(),
        );
        watch(async, query);
        async.elapse(ttl + second * 2);
        expect(query.currentData(), 2);
        query.dispose();
      });
    });

    test('that throws does not stop anything', () {
      final errors = <Object>[];
      runZonedGuarded(
        () => fakeAsync((async) {
          final query = build(onExpired: (_, _) => throw StateError('mine'));
          watch(async, query);
          duration = second * 30;
          async.elapse(ttl + second * 30);
          expect(query.currentData(), 2);
          query.dispose();
        }),
        (error, _) => errors.add(error),
      );
      expect(errors, hasLength(1));
    });

    test('runs on resume() for data that expired while paused', () async {
      final query = QueryTrooper<int, ()>(
        namespace: 'q',
        config: const TrooperConfig(timeToLive: Duration(milliseconds: 30)),
        sideEffects: TrooperSideEffects(
          onExpired: (data, _) => expired.add('$data'),
        ),
        fetch: (_) async => ++requests,
      );
      final subscription = query
          .watch(initialParameter: (), eager: true)
          .listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 5));
      query.pause();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(expired, isEmpty);
      query.resume();
      expect(expired, ['1']);
      expect(requests, 2);
      await subscription.cancel();
      await query.dispose();
    });

    test('runs for a stream, but not for local state', () {
      fakeAsync((async) {
        const config = TrooperConfig(timeToLive: ttl);
        final source = StreamController<int>();
        final stream = StreamTrooper<int, ()>(
          namespace: 's',
          config: config,
          sideEffects: TrooperSideEffects(
            onExpired: (data, _) => expired.add('stream $data'),
          ),
          streamFactory: (_, _) => source.stream,
        );
        final local = LocalTrooper<int>(
          namespace: 'l',
          initialValue: 0,
          config: config,
          sideEffects: TrooperSideEffects(
            onExpired: (data, _) => expired.add('local $data'),
          ),
        );
        stream.watch(initialParameter: (), eager: true).listen((_) {});
        local.stream.listen((_) {});
        local.set(1);
        source.add(5);
        async.elapse(ttl + second);
        expect(expired, ['stream 5']);
        stream.dispose();
        local.dispose();
      });
    });
  });

  group('keyed', () {
    KeyedQueryTrooper<String, int, ()> buildKeyed({bool release = false}) =>
        KeyedQueryTrooper(
          namespace: 'offers',
          releaseUnwatchedKeys: release,
          config: const TrooperConfig(
            timeToLive: ttl,
            refetchBeforeExpiry: Duration(seconds: 20),
            stalePolicy: StalePolicy.discardStaleOnRefresh,
          ),
          sideEffects: KeyedTrooperSideEffects(
            onExpired: (key, data, _) => expired.add('$key $data'),
          ),
          fetch: (key, _) async {
            requests++;
            await Future<void>.delayed(duration);
            return requests;
          },
        );

    test('only watched keys load again', () {
      fakeAsync((async) {
        final offers = buildKeyed();
        offers.watchKey('a', initialParameter: (), eager: true).listen((_) {});
        offers.triggerKey('b', ());
        async.elapse(second);
        expect(requests, 2);
        duration = second * 60;
        async.elapse(ttl + second);
        expect(requests, 3);
        expect(expired, ['a 2']);
        expect(offers.currentKey('a'), isA<DataLoading<int>>());
        expect(offers.currentKeyData('b'), 2);
        offers.dispose();
        async.flushMicrotasks();
      });
    });

    test('a removed, released or disposed key leaves no timer', () {
      fakeAsync((async) {
        for (final release in [true, false]) {
          final offers = buildKeyed(release: release);
          final subscription = offers
              .watchKey('a', initialParameter: (), eager: true)
              .listen((_) {});
          async.elapse(second);
          expect(async.pendingTimers, hasLength(1));
          offers.pause();
          expect(async.pendingTimers, isEmpty);
          offers.resume();
          expect(async.pendingTimers, hasLength(1));
          release ? subscription.cancel() : offers.removeKey('a');
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
          offers.dispose();
          async.flushMicrotasks();
        }
      });
    });
  });
}
