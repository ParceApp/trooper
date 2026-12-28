import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

typedef _PageParam = ({() filter, int page});
typedef _Feed = LoadMoreData<List<String>, int>;

class _Shop extends TrooperController {
  final List<int> requests = [];

  late final page = query<List<String>, _PageParam>(
    namespace: 'page',
    fetch: (p) async {
      requests.add(p.page);
      return ['item ${p.page}'];
    },
  );
  late final feed = loadMore(
    source: page,
    initialPageParam: 0,
    nextPageParam: (_, all) => all.length,
  );
  late final cart = local<List<String>>(
    namespace: 'cart',
    initialValue: const [],
  );
  late final drafts = keyedLocal<int, String>(
    namespace: 'drafts',
    initialValue: 'empty',
  );
}

void main() {
  late _Shop shop;

  setUp(() => shop = _Shop());
  tearDown(() => shop.dispose());

  group('a watched feed', () {
    late List<StatefulData<_Feed>> states;

    setUp(() async {
      states = [];
      final screen = shop.feed
          .watch(initialParameter: (), eager: true)
          .listen(states.add);
      addTearDown(screen.cancel);
      await pumpEventQueue();
      shop.requests.clear();
      states.clear();
    });

    final invalidations = <String, void Function()>{
      'the feed': () => shop.feed.invalidate(),
      'its source': () => shop.page.invalidate(),
      'the controller': () => shop.invalidate(),
      'everything at once': () => shop
        ..feed.invalidate()
        ..page.invalidate()
        ..invalidate(),
    };
    invalidations.forEach((name, invalidate) {
      test('loads once and keeps its pages if $name is invalidated', () async {
        invalidate();
        expect(shop.feed.currentData()?.items, ['item 0']);
        await pumpEventQueue();
        expect(shop.feed.current(), isNot(isA<DataRefreshing<_Feed>>()));
        expect(shop.feed.currentData()?.items, ['item 0']);
        expect(shop.requests, [0]);
        expect(states, everyElement(isA<DataLoaded<_Feed>>()));
      });
    });

    test('get() right after invalidate() returns new data', () async {
      shop.feed.invalidate();
      await shop.feed.get(());
      await pumpEventQueue();
      expect(shop.requests, [0]);
    });

    test('invalidate() ends a running next page', () async {
      final next = shop.feed.fetchNextPage();
      shop.feed.invalidate();
      await next;
      await pumpEventQueue();
      expect(shop.feed.currentData()?.items, ['item 0']);
      expect(shop.feed.currentData()?.isFetchingNextPage, isFalse);
    });

    test('clear() empties it without loading', () async {
      shop
        ..invalidate()
        ..clear();
      await pumpEventQueue();
      expect(shop.feed.current(), isA<DataInitial<_Feed>>());
      expect(shop.requests, isEmpty);
    });
  });

  for (final isWatched in [true, false]) {
    final name = isWatched ? 'watched' : 'unwatched';
    test('clear() shows the initial value of $name local state', () async {
      final states = <StatefulData<Object?>>[];
      if (isWatched) {
        final cart = shop.cart.stream.listen(states.add);
        final draft = shop.drafts[1].stream.listen(states.add);
        addTearDown(cart.cancel);
        addTearDown(draft.cancel);
      }
      shop
        ..cart.set(['shoes'])
        ..drafts.setKey(1, 'text');
      await pumpEventQueue();
      states.clear();

      shop.clear();
      await pumpEventQueue();

      expect(shop.cart.current(), isA<DataLoaded<List<String>>>());
      expect(shop.cart.currentData(), isEmpty);
      expect(shop.drafts[1].current(), isA<DataLoaded<String>>());
      expect(shop.drafts[1].currentData(), 'empty');
      expect(states, everyElement(isA<DataLoaded<Object?>>()));
    });
  }

  test('a value built per key comes back as well', () {
    final tabs = KeyedLocalTrooper<int, String>.builder(
      namespace: 'tabs',
      initialValueFactory: (key) => 'tab $key',
    );
    addTearDown(tabs.dispose);
    tabs
      ..setKey(1, 'other')
      ..clear();
    expect(tabs[1].currentData(), 'tab 1');
  });

  test('removeKey() shows the initial value of a local key', () {
    shop.drafts
      ..setKey(1, 'one')
      ..setKey(2, 'two')
      ..removeKey(1);
    expect(shop.drafts[1].currentData(), 'empty');
    expect(shop.drafts[2].currentData(), 'two');
    expect(shop.drafts.stream.currentDataMap, {2: 'two'});
  });

  test('invalidate() keeps local state, which cannot be loaded again', () {
    shop
      ..cart.set(['shoes'])
      ..drafts.setKey(1, 'text')
      ..cart.invalidate()
      ..drafts.invalidateKey(1)
      ..drafts[1].invalidate()
      ..drafts.invalidate()
      ..invalidate();
    expect(shop.cart.currentData(), ['shoes']);
    expect(shop.drafts[1].currentData(), 'text');
  });

  test('clear() on a watched query deletes without loading', () async {
    var loads = 0;
    final query = QueryTrooper<int, ()>(
      namespace: 'count',
      fetch: (_) async => ++loads,
    );
    addTearDown(query.dispose);
    final screen = query
        .watch(initialParameter: (), eager: true)
        .listen((_) {});
    addTearDown(screen.cancel);
    await pumpEventQueue();

    query.clear();
    await pumpEventQueue();
    expect(query.current(), isA<DataInitial<int>>());
    expect(loads, 1);

    expect(await query.get(()), 2, reason: 'the cache is empty');
  });

  group('a watched feed is cleared with its source and loads nothing', () {
    late _Topics topics;
    late LoadMore<List<String>, (), int> feed;

    Future<void> open(Accessor<List<String>, ({() filter, int page})> source) {
      feed = topics.loadMore(
        source: source,
        initialPageParam: 0,
        nextPageParam: (_, all) => all.length,
      );
      final screen = feed
          .watch(initialParameter: (), eager: true)
          .listen((_) {});
      addTearDown(screen.cancel);
      return pumpEventQueue();
    }

    setUp(() => topics = _Topics());
    tearDown(() => topics.dispose());

    Future<void> expectCleared() async {
      await pumpEventQueue();
      expect(topics.requests, ['all 0']);
      expect(feed.current(), isA<DataInitial<_Feed>>());
      await feed.get(());
      expect(topics.requests, hasLength(2), reason: 'it can load again');
    }

    test('query.clear()', () async {
      await open(topics.pages);
      topics.pages.clear();
      await expectCleared();
    });

    test('query.clear() right after invalidate()', () async {
      await open(topics.pages);
      topics.pages
        ..invalidate()
        ..clear();
      await expectCleared();
    });

    test('keyed.clear()', () async {
      await open(topics.byTopic['all']);
      topics.byTopic.clear().ignore();
      await expectCleared();
    });

    test('keyed.removeKey()', () async {
      await open(topics.byTopic['all']);
      topics.byTopic.removeKey('all').ignore();
      await expectCleared();
    });

    test('and still follows a key that was removed before', () async {
      await open(topics.byTopic['all']);
      await topics.byTopic.removeKey('all');
      await feed.get(());
      topics.requests.clear();
      topics.byTopic.invalidateKey('all');
      await pumpEventQueue();
      expect(topics.requests, ['all 0']);
    });
  });

  for (final policy in StalePolicy.values) {
    test('clear() ends a reload of the same moment (${policy.name})', () async {
      final account = _Account(TrooperConfig(stalePolicy: policy));
      addTearDown(account.dispose);
      final screens = [
        account.orders.watch(initialParameter: (), eager: true).listen((_) {}),
        account.user[1].watch(initialParameter: (), eager: true).listen((_) {}),
        account.user[2].watch(initialParameter: (), eager: true).listen((_) {}),
        account.chat.watch(initialParameter: (), eager: true).listen((_) {}),
        account.room[1].watch(initialParameter: (), eager: true).listen((_) {}),
      ];
      addTearDown(() => screens.map((s) => s.cancel()).wait);
      await pumpEventQueue();
      expect(account.loads, hasLength(5));

      account
        ..invalidate()
        ..invalidate()
        ..clear()
        // Streams connect inside invalidate(). Only what follows counts.
        ..loads.clear();
      await pumpEventQueue();
      expect(account.loads, isEmpty);
      expect(account.orders.current(), isA<DataInitial<String>>());
      expect(account.user[1].current(), isA<DataInitial<String>>());
      expect(account.chat.current(), isA<DataInitial<String>>());
      expect(account.room[1].current(), isA<DataInitial<String>>());
    });

    test(
      'removeKey() ends only the reload of its key (${policy.name})',
      () async {
        final account = _Account(TrooperConfig(stalePolicy: policy));
        addTearDown(account.dispose);
        for (final id in [1, 2]) {
          final screen = account.user[id]
              .watch(initialParameter: (), eager: true)
              .listen((_) {});
          addTearDown(screen.cancel);
        }
        await pumpEventQueue();

        account.loads.clear();
        account.user
          ..invalidate()
          ..removeKey(1).ignore();
        await pumpEventQueue();
        expect(account.loads, ['user 2']);
      },
    );

    test(
      'two invalidations in one moment load once (${policy.name})',
      () async {
        final account = _Account(TrooperConfig(stalePolicy: policy));
        addTearDown(account.dispose);
        final screen = account.orders
            .watch(initialParameter: (), eager: true)
            .listen((_) {});
        addTearDown(screen.cancel);
        await pumpEventQueue();

        account.loads.clear();
        account.orders
          ..invalidate()
          ..invalidate();
        await pumpEventQueue();
        expect(account.loads, ['orders']);
        expect(account.orders.currentData(), 'orders');
      },
    );
  }

  group('controller.clear() while a mutation runs', () {
    late _Checkout checkout;
    late List<StatefulData<String>> states;

    setUp(() {
      checkout = _Checkout();
      states = [];
      checkout.pay.stream.listen(states.add);
    });
    tearDown(() => checkout.dispose());

    test('hides its result but still ends it normally', () async {
      final first = checkout.pay((id: 'a'));
      final waiting = checkout.pay((id: 'b'));
      await pumpEventQueue();
      expect(checkout.pay.currentState, isA<DataLoading<String>>());

      checkout.clear();
      states.clear();
      checkout.gates['a']!.complete();
      checkout.gates['b']!.complete();
      expect(await Future.wait([first, waiting]), ['a', 'b']);
      expect(checkout.succeeded, ['a', 'b']);
      expect(checkout.invalidated.calls, ['invalidate', 'invalidate']);
      await pumpEventQueue();
      expect(states, everyElement(isA<DataInitial<String>>()));
      expect(checkout.pay.currentState, isA<DataInitial<String>>());
    });

    test('hides its error', () async {
      final running = checkout.pay((id: 'a'));
      await pumpEventQueue();
      checkout.clear();
      checkout.gates['a']!.completeError(StateError('offline'));
      await expectLater(running, throwsStateError);
      expect(checkout.pay.currentState, isA<DataInitial<String>>());
    });

    test('shows the next mutation as usual', () async {
      final old = checkout.pay((id: 'a'));
      await pumpEventQueue();
      checkout.clear();
      final next = checkout.pay((id: 'b'));
      checkout.gates['a']!.complete();
      await old;
      await pumpEventQueue();
      expect(checkout.pay.currentState, isA<DataLoading<String>>());
      checkout.gates['b']!.complete();
      await next;
      expect(checkout.pay.currentState.dataOrNull, 'b');
    });

    test('works from onSuccess of the logout itself', () async {
      await checkout.logout(());
      await pumpEventQueue();
      expect(checkout.logout.currentState, isA<DataInitial<String>>());
      await checkout.logout(());
      expect(checkout.logouts, 2);
    });

    test('invalidate() does not hide it', () async {
      final running = checkout.pay((id: 'a'));
      await pumpEventQueue();
      checkout.pay.invalidate();
      checkout.gates['a']!.complete();
      await running;
      expect(checkout.pay.currentState.dataOrNull, 'a');
    });
  });

  test('controller.clear() clears extra targets that support it', () async {
    final clearable = _Notes();
    final other = _Badge();
    final controller = _WithExtras([clearable, other]);
    addTearDown(controller.dispose);

    controller.invalidate();
    expect(clearable.calls, ['invalidate']);
    expect(other.calls, ['invalidate']);
    controller.clear();
    expect(clearable.calls, ['invalidate', 'clear']);
    expect(other.calls, ['invalidate', 'invalidate']);
  });
}

class _Checkout extends TrooperController {
  final Map<String, Completer<void>> gates = {
    'a': Completer(),
    'b': Completer(),
  };
  final List<String> succeeded = [];
  final _Badge invalidated = _Badge();
  int logouts = 0;

  late final pay = mutation<String, ({String id})>(
    namespace: 'pay',
    action: (p) async {
      await gates[p.id]!.future;
      return p.id;
    },
    invalidateOnSuccess: [invalidated],
    sideEffects: TrooperMutationSideEffects(
      onSuccess: (id, _) => succeeded.add(id),
    ),
  );
  late final logout = mutation<String, ()>(
    namespace: 'logout',
    action: (_) async => 'bye ${++logouts}',
    sideEffects: TrooperMutationSideEffects(onSuccess: (_, _) => clear()),
  );
}

class _Topics extends TrooperController {
  final List<String> requests = [];

  Future<List<String>> _load(String topic, int page) async {
    requests.add('$topic $page');
    return ['$topic $page'];
  }

  late final pages = query<List<String>, ({() filter, int page})>(
    namespace: 'pages',
    fetch: (p) => _load('all', p.page),
  );
  late final byTopic =
      keyedQuery<String, List<String>, ({() filter, int page})>(
        namespace: 'by_topic',
        fetch: (topic, p) => _load(topic, p.page),
      );
}

class _Account extends TrooperController {
  _Account(TrooperConfig config) : super(defaultConfig: config);

  final List<String> loads = [];

  Future<String> _load(String name) async {
    loads.add(name);
    return name;
  }

  late final orders = query<String, ()>(
    namespace: 'orders',
    fetch: (_) => _load('orders'),
  );
  late final user = keyedQuery<int, String, ()>(
    namespace: 'user',
    fetch: (id, _) => _load('user $id'),
  );
  late final chat = stream<String, ()>(
    namespace: 'chat',
    streamFactory: (_, _) => Stream.multi((c) {
      loads.add('live chat');
      c.add('chat');
    }),
  );
  late final room = keyedStream<int, String, ()>(
    namespace: 'room',
    streamFactory: (id, _, _) => Stream.multi((c) {
      loads.add('live room');
      c.add('room');
    }),
  );
}

class _WithExtras extends TrooperController {
  _WithExtras(this.extraInvalidatables);

  @override
  final List<Invalidatable> extraInvalidatables;
}

class _Badge implements Invalidatable {
  final List<String> calls = [];

  @override
  void invalidate() => calls.add('invalidate');
}

class _Notes extends _Badge implements Clearable {
  @override
  void clear() => calls.add('clear');
}
