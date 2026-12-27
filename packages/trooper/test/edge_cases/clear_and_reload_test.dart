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
  late final cart = local<List<String>, ()>(
    namespace: 'cart',
    initialValue: const [],
  );
  late final drafts = keyedLocal<int, String, ()>(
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

    test('clearAll() empties it without loading', () async {
      shop
        ..invalidate()
        ..clearAll();
      await pumpEventQueue();
      expect(shop.feed.current(), isA<DataInitial<_Feed>>());
      expect(shop.requests, isEmpty);
    });
  });

  for (final isWatched in [true, false]) {
    final name = isWatched ? 'watched' : 'unwatched';
    test('clearAll() shows the initial value of $name local state', () async {
      final states = <StatefulData<Object?>>[];
      if (isWatched) {
        final cart = shop.cart.stream.listen(states.add);
        final draft = shop.drafts[1].stream.listen(states.add);
        addTearDown(cart.cancel);
        addTearDown(draft.cancel);
      }
      shop
        ..cart.set(['shoes'], ())
        ..drafts.setKey(1, 'text', ());
      await pumpEventQueue();
      states.clear();

      shop.clearAll();
      await pumpEventQueue();

      expect(shop.cart.current(), isA<DataLoaded<List<String>>>());
      expect(shop.cart.currentData(), isEmpty);
      expect(shop.drafts[1].current(), isA<DataLoaded<String>>());
      expect(shop.drafts[1].currentData(), 'empty');
      expect(states, everyElement(isA<DataLoaded<Object?>>()));
    });
  }

  test('a value built per key comes back as well', () {
    final tabs = KeyedLocalTrooper<int, String, ()>.builder(
      namespace: 'tabs',
      initialValueFactory: (key) => 'tab $key',
    );
    addTearDown(tabs.dispose);
    tabs
      ..setKey(1, 'other', ())
      ..invalidate();
    expect(tabs[1].currentData(), 'tab 1');
  });

  test('invalidateKey() shows the initial value of a local key', () {
    shop.drafts
      ..setKey(1, 'one', ())
      ..setKey(2, 'two', ())
      ..invalidateKey(1);
    expect(shop.drafts[1].currentData(), 'empty');
    expect(shop.drafts[2].currentData(), 'two');
    expect(shop.drafts.stream.currentDataMap, {2: 'two'});
  });
}
