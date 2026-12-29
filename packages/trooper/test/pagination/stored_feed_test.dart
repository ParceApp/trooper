import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

typedef PageParam = ({() filter, int page});
typedef Feed = LoadMore<List<String>, (), int>;

const ttl = Duration(milliseconds: 80);

Future<void> settle([int milliseconds = 10]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  late InMemoryStorageBackend storage;
  late bool isOffline;
  late List<int> requests;
  late String version;

  setUp(() {
    storage = InMemoryStorageBackend();
    isOffline = false;
    requests = [];
    version = 'a';
  });

  /// The page query and its feed after an app start.
  (QueryTrooper<List<String>, PageParam>, Feed) start({
    StalePolicy stalePolicy = StalePolicy.keepStaleWhileRevalidate,
    Duration timeToLive = ttl,
    bool isStored = true,
    bool throughAccessor = false,
  }) {
    final pages = QueryTrooper<List<String>, PageParam>(
      namespace: 'articles',
      persist: isStored ? .to(storage, .list(.string)) : .none,
      config: TrooperConfig(timeToLive: timeToLive, stalePolicy: stalePolicy),
      fetch: (p) async {
        requests.add(p.page);
        if (isOffline) throw StateError('offline');
        return ['$version${p.page}'];
      },
    );
    final feed = Feed(
      source: throughAccessor ? pages.accessor : pages,
      initialPageParam: 1,
      nextPageParam: (_, all) => all.length + 1,
    );
    addTearDown(() async {
      await feed.dispose();
      await pages.dispose();
    });
    return (pages, feed);
  }

  /// An earlier session that stored page 1.
  Future<void> storeFirstPage() async {
    final (pages, feed) = start();
    await feed.get(());
    await settle(0);
    await feed.dispose();
    await pages.dispose();
    requests.clear();
  }

  group('a stored first page after a restart', () {
    for (final throughAccessor in [false, true]) {
      test('is shown without a request while it is fresh '
          '(accessor: $throughAccessor)', () async {
        await storeFirstPage();
        isOffline = true;
        final (_, feed) = start(throughAccessor: throughAccessor);
        final data = await feed.get(());
        expect(data.items, ['a1']);
        expect(feed.current(), isA<DataLoaded<Object?>>());
        expect(feed.current(), isNot(isA<DataRefreshing<Object?>>()));
        expect(feed.current().metadataOrNull?.source, DataSource.storage);
        expect(requests, isEmpty);
      });
    }

    test('continues with the next page', () async {
      await storeFirstPage();
      final (_, feed) = start();
      await feed.get(());
      await feed.fetchNextPage();
      expect(feed.currentData()!.items, ['a1', 'a2']);
      expect(requests, [2]);
    });

    test('stays next to the error if it expired and loading fails', () async {
      await storeFirstPage();
      await settle(100);
      isOffline = true;
      final (_, feed) = start();
      final states = <StatefulData<LoadMoreData<List<String>, int>>>[];
      final subscription = feed.stream.listen(states.add);
      final data = await feed.get(());
      await settle();
      await subscription.cancel();
      expect(data.items, ['a1']);
      expect(states, [
        isA<DataInitial<Object?>>(),
        isA<DataLoading<Object?>>(),
        isA<DataRefreshing<LoadMoreData<List<String>, int>>>()
            .having((s) => s.data.items, 'items', ['a1'])
            .having((s) => s.metadata?.isStale, 'isStale', isTrue),
        isA<DataError<LoadMoreData<List<String>, int>>>().having(
          (s) => s.staleData?.items,
          'staleData',
          ['a1'],
        ),
      ]);
    });

    test('is replaced if it expired and loading succeeds', () async {
      await storeFirstPage();
      await settle(100);
      version = 'b';
      final (_, feed) = start();
      await feed.get(());
      await settle();
      expect(feed.currentData()!.items, ['b1']);
      expect(requests, [1]);
    });

    test('is not shown if it expired and stale data is unwanted', () async {
      await storeFirstPage();
      await settle(100);
      isOffline = true;
      final (_, feed) = start(stalePolicy: StalePolicy.discardStaleOnRefresh);
      await expectLater(feed.get(()), throwsStateError);
      expect(
        feed.current(),
        isA<DataError<LoadMoreData<List<String>, int>>>().having(
          (s) => s.staleData,
          'staleData',
          isNull,
        ),
      );
    });

    test('is deleted and loaded again if it cannot be read', () async {
      await storeFirstPage();
      for (final key in await storage.getAllKeys()) {
        await storage.write(key, 'broken');
      }
      isOffline = true;
      final (_, feed) = start();
      await expectLater(feed.get(()), throwsStateError);
      await settle(0);
      expect(await storage.getAllKeys(), isEmpty);
    });

    test('is skipped by refresh()', () async {
      await storeFirstPage();
      version = 'b';
      final (_, feed) = start();
      expect((await feed.refresh(())).items, ['b1']);
    });

    test('does not come back after the feed was invalidated', () async {
      await storeFirstPage();
      version = 'b';
      final (_, feed) = start();
      feed.invalidate();
      expect((await feed.get(())).items, ['b1']);
    });

    test('reloads when its query is invalidated', () async {
      await storeFirstPage();
      version = 'b';
      final (pages, feed) = start();
      final subscription = feed
          .watch(initialParameter: (), eager: true)
          .listen((_) {});
      await settle();
      expect(feed.currentData()!.items, ['a1']);
      pages.invalidate();
      await settle();
      expect(feed.currentData()!.items, ['b1']);
      await subscription.cancel();
    });

    for (final (name, wipe) in [
      ('clear()', (QueryTrooper<List<String>, PageParam> q) => q.clear()),
      (
        'invalidate()',
        (QueryTrooper<List<String>, PageParam> q) => q.invalidate(),
      ),
    ]) {
      test('is dropped if $name runs while it is read', () async {
        await storeFirstPage();
        version = 'b';
        final (pages, feed) = start();
        final read = feed
            .get(())
            .then<Object?>((d) => d.items, onError: (_) {});
        wipe(pages);
        expect(await read, isNot(['a1']));
        await settle();
        expect(feed.currentData()?.items, isNot(['a1']));
      });
    }
  });

  test('without persist: every first page is requested', () async {
    final (_, feed) = start(isStored: false);
    await feed.get(());
    feed.clear();
    await feed.get(());
    expect(requests, [1, 1]);
  });

  group('loaded pages with discardStaleOnRefresh', () {
    late Feed feed;
    late QueryTrooper<List<String>, PageParam> pages;

    setUp(() async {
      (pages, feed) = start(
        isStored: false,
        stalePolicy: StalePolicy.discardStaleOnRefresh,
      );
      await feed.get(());
      isOffline = true;
    });

    for (final (name, reload) in [
      ('refresh()', () => feed.refresh(()).ignore()),
      ('invalidate()', () => feed.invalidate()),
      ('invalidate() of the query', () => pages.invalidate()),
    ]) {
      test('are hidden by $name', () async {
        final states = <StatefulData<LoadMoreData<List<String>, int>>>[];
        final subscription = feed.stream.listen(states.add);
        await settle();
        states.clear();
        reload();
        await settle();
        await subscription.cancel();
        expect(states, [
          isA<DataLoading<Object?>>(),
          isA<DataError<LoadMoreData<List<String>, int>>>().having(
            (s) => s.staleData,
            'staleData',
            isNull,
          ),
        ]);
      });
    }
  });
}
