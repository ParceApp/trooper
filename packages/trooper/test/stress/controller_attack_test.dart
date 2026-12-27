// Adversarial tests for TrooperController, TrooperMutation and the mutation
// queue.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  group('controller', () {
    test(
      'C-01 clearAll purges troopers not used in this session',
      () async {
        final storage = GatedStorage();
        final yesterday = _Shop(storage);
        await yesterday.orders.get(());
        await settle();
        await yesterday.dispose();
        expect(storage.data, isNotEmpty);

        // Next app start: the user logs out before opening the orders screen.
        final today = _Shop(storage)..clearAll();
        await settle();
        await today.dispose();
        expect(storage.data, isEmpty, reason: 'orders survive the logout');
      },
      skip:
          'Open decision: a controller does not know unused late final troopers',
    );

    test(
      'C-02 a field first used while pausing does not break pause',
      () async {
        final c = _Lazy();
        c.first;
        final pausing = Future.sync(c.pause);
        await Future<void>.delayed(Duration.zero);
        c.second; // e.g. a widget builds for the first time
        c.slow.complete();
        await expectLater(pausing, completes);
        await c.dispose();
      },
    );

    test('C-03 one hanging child does not block the other children', () async {
      final c = _HangingChild();
      final other = c.other;
      await mustFinish(
        c.dispose(),
        'controller.dispose()',
      ).then<void>((_) {}, onError: (Object _) {});
      expect(other.isDisposed, isTrue);
    });

    test('C-04 disposing one controller keeps a cache it shares', () async {
      final cache = CacheStore();
      final a = _Counter(cache);
      final b = _Counter(cache);
      await a.value.get(());
      await a.dispose();
      final result = await b.value
          .get(())
          .then<Object>((v) => v, onError: (Object e) => e);
      await b.dispose();
      expect(result, 1);
    });

    test('C-06 the next screen can use the app cache again', () async {
      final appCache = CacheStore();
      final firstScreen = _Counter(appCache);
      await firstScreen.value.get(());
      await firstScreen.dispose(); // the only user of the cache for a moment
      final secondScreen = _Counter(appCache);
      final result = await Future.sync(
        () => secondScreen.value.get(()),
      ).then<Object>((v) => v, onError: (Object e) => e);
      await secondScreen.dispose();
      expect(result, 1);
    });

    test('C-05 same namespace with other types never mixes up', () async {
      // Two good answers: each query gets its own data, or the controller
      // rejects the second one with a clear StateError.
      final c = _Twins();
      final a = c.numbers.get(());
      final result = await Future.sync(
        () => c.texts.get(()),
      ).then<Object>((v) => v, onError: (Object e) => e);
      await a;
      await c.dispose();
      expect(result, anyOf('text', isA<StateError>()));
    });
  });

  group('mutation', () {
    test('M-01 a mutation cancelled in the queue is not sent', () async {
      final gate = Completer<void>();
      final sent = <int>[];
      final m = TrooperMutation<void, ({int id})>(
        namespace: 'pay',
        action: (p) async {
          sent.add(p.id);
          if (p.id == 1) await gate.future;
        },
      );
      final first = m((id: 1));
      final token = TrooperCancelToken();
      final second = m((
        id: 2,
      ), cancelToken: token).then<void>((_) {}, onError: (_) {});
      await settle();
      token.cancel();
      gate.complete();
      await first;
      await second;
      await m.dispose();
      expect(sent, [1], reason: 'the cancelled payment was sent');
    });

    test('M-02 dispose cancels the token of a running mutation', () async {
      late TrooperCancelToken token;
      final m = TrooperMutation<void, ()>.cancellable(
        namespace: 'upload',
        action: (_, t) {
          token = t;
          return Completer<void>().future;
        },
      );
      m(()).ignore();
      await settle();
      await m.dispose();
      expect(token.isCancelled, isTrue);
    });

    test('M-03 onSuccess may await another mutation', () async {
      final queue = TrooperMutationQueue();
      final log = TrooperMutation<void, ()>(
        namespace: 'log',
        action: (_) async {},
        queue: queue,
      );
      final save = TrooperMutation<void, ()>(
        namespace: 'save',
        action: (_) async {},
        queue: queue,
        sideEffects: TrooperMutationSideEffects(onSuccess: (_, _) => log(())),
      );
      await mustFinish(save(()), 'two mutations on one queue deadlock');
    });

    test('M-04 a failing invalidate target keeps the success', () async {
      final m = TrooperMutation<int, ()>(
        namespace: 'save',
        action: (_) async => 1,
        invalidateOnSuccess: [_Failing()],
      );
      final result = await runZonedGuarded(
        () => m(()).then<Object>((v) => v, onError: (Object e) => e),
        (_, _) {},
      );
      final state = m.currentState;
      await m.dispose();
      expect(result, 1);
      expect(state, isA<DataLoaded<int>>());
    });

    test('M-05 queued mutations of a disposed one are not sent', () async {
      final queue = TrooperMutationQueue();
      final gate = Completer<void>();
      queue.add(() => gate.future).ignore();
      var sent = 0;
      final m = TrooperMutation<void, ()>(
        namespace: 'save',
        action: (_) async => sent++,
        queue: queue,
      );
      m(()).ignore();
      await m.dispose();
      gate.complete();
      await settle();
      await queue.dispose();
      expect(sent, 0);
    });
  });

  group('load more', () {
    test('F-01 two feeds over one source keep their own pages', () async {
      final source = QueryTrooper<List<String>, ({(String,) filter, int page})>(
        namespace: 'articles',
        fetch: (p) async {
          await Future<void>.delayed(const Duration(milliseconds: 2));
          return ['${p.filter.$1}-${p.page}'];
        },
        config: const TrooperConfig.noCache(),
      );
      LoadMore<List<String>, (String,), int> feed() => LoadMore(
        source: source,
        initialPageParam: 1,
        nextPageParam: (_, all) => all.length + 1,
      );
      final (tech, sport) = (feed(), feed());
      final (a, b) = await (tech.get(('tech',)), sport.get(('sport',))).wait;
      await (tech.dispose(), sport.dispose()).wait;
      await source.dispose();
      expect(a.items, ['tech-1']);
      expect(b.items, ['sport-1']);
    });
  });

  group('retry', () {
    test('R-01 unlimited exponential retries never overflow', () {
      const policy = RetryPolicy.exponential(maxRetries: 5000);
      for (var attempt = 1; attempt <= 5000; attempt++) {
        expect(
          policy.delayForAttempt(attempt),
          greaterThan(Duration.zero),
          reason: 'attempt $attempt',
        );
      }
    });
  });
}

class _Shop extends TrooperController {
  _Shop(StorageBackend storage) : super(defaultStorage: storage);

  late final orders = query<String, ()>(
    namespace: 'orders',
    fetch: (_) async => 'private',
    codec: TrooperCodec.string,
  );
}

class _Lazy extends TrooperController {
  final Completer<void> slow = Completer<void>();
  late final first = manage(_SlowPause(slow));
  late final second = query<int, ()>(namespace: 'b', fetch: (_) async => 1);
}

class _SlowPause with LifecycleAware {
  _SlowPause(this.gate);
  final Completer<void> gate;

  @override
  Future<void> pause() => gate.future;
}

class _HangingChild extends TrooperController {
  _HangingChild() {
    other;
    manage(_NeverDisposed());
  }
  late final other = query<int, ()>(namespace: 'b', fetch: (_) async => 1);
}

class _NeverDisposed with LifecycleAware {
  @override
  Future<void> dispose() => Completer<void>().future;
}

class _Counter extends TrooperController {
  _Counter(CacheStore cache) : super(defaultCache: cache);
  late final value = query<int, ()>(namespace: 'n', fetch: (_) async => 1);
}

class _Twins extends TrooperController {
  _Twins() : super(defaultQueryQueue: TrooperQueryQueue());
  late final numbers = query<int, ()>(namespace: 'x', fetch: (_) async => 1);
  late final texts = query<String, ()>(
    namespace: 'x',
    fetch: (_) async => 'text',
  );
}

class _Failing implements Invalidatable {
  @override
  void invalidate() => throw StateError('broken target');
}
