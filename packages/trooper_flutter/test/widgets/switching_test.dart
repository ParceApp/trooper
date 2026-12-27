import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

Widget text(BuildContext context, Object? data) => Text('$data');
Widget old(BuildContext context, Object? previous) => Text('old $previous');

final spinner = find.byType(CircularProgressIndicator);

extension on WidgetTester {
  /// A stream that ends waits for a future of the real event loop.
  Future<void> streamsClose() async {
    await runAsync(() => Future<void>.delayed(Duration.zero));
    await pump(Duration.zero);
    await pump();
  }
}

void main() {
  late FakeApi api;
  late ShopController c;

  setUp(() {
    api = FakeApi();
    c = ShopController(api);
  });

  Widget builder(Accessor<Object?, ()> source) => TrooperBuilder(
    source,
    data: text,
    loading: (_) => const Text('loading'),
    error: (_, error, retry) =>
        TextButton(onPressed: retry, child: Text('$error')),
    switching: old,
  );

  /// Shows [first] with its data and then [second], which keeps loading.
  Future<void> change(
    WidgetTester tester,
    Accessor<Object?, ()> first,
    Accessor<Object?, ()> second,
  ) async {
    await tester.show(builder(first));
    await tester.pumpAndSettle();
    api.gate = Completer();
    await tester.show(builder(second));
  }

  Future<void> answer(WidgetTester tester) async {
    api.gate!.complete();
    api.gate = null;
    await tester.pumpAndSettle();
  }

  group('switching shows the previous data', () {
    testWidgets('while another parameter loads', (tester) async {
      await change(
        tester,
        c.search.withParams((term: 'a')),
        c.search.withParams((term: 'b')),
      );
      expect(find.text('old search a'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('old search a'), findsOneWidget);
      await answer(tester);
      expect(find.text('search b'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.finish(c);
    });

    testWidgets('while another key loads', (tester) async {
      await change(tester, c.items[1], c.items[2]);
      expect(find.text('old item 1'), findsOneWidget);
      await answer(tester);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('while the first page of another filter loads', (tester) async {
      final lists = _ListController(api);
      await change(
        tester,
        lists.books.withParams((genre: 'crime')).select((b) => b.pages.first),
        lists.books.withParams((genre: 'poetry')).select((b) => b.pages.first),
      );
      expect(find.text('old crime 1'), findsOneWidget);
      await answer(tester);
      expect(find.text('poetry 1'), findsOneWidget);
      lists.dispose().ignore();
      await tester.finish(c);
    });

    testWidgets('while the storage is read', (tester) async {
      final stored = _StoredController(api);
      await change(
        tester,
        stored.search.withParams((term: 'a')),
        stored.search.withParams((term: 'b')),
      );
      expect(find.text('old search a'), findsOneWidget);
      await tester.pump();
      expect(find.text('old search a'), findsOneWidget);
      await answer(tester);
      expect(find.text('search b'), findsOneWidget);
      stored.dispose().ignore();
      await tester.finish(c);
    });

    testWidgets('of the last source that had any', (tester) async {
      await change(tester, c.items[1], c.items[2]);
      await tester.show(builder(c.items[3]));
      expect(find.text('old item 1'), findsOneWidget);
      await answer(tester);
      expect(find.text('item 3'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('of two joined sources', (tester) async {
      await change(tester, c.items[1].and(c.feed), c.items[2].and(c.feed));
      expect(find.text('old (item 1, feed)'), findsOneWidget);
      await answer(tester);
      expect(find.text('(item 2, feed)'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('also for TrooperBuilder.state', (tester) async {
      Widget builder(int id) => TrooperBuilder.state(
        c.items[id],
        builder: (_, state) => Text('${state.dataOrNull}'),
        switching: old,
      );
      await tester.show(builder(1));
      await tester.pumpAndSettle();
      api.gate = Completer();
      await tester.show(builder(2));
      expect(find.text('old item 1'), findsOneWidget);
      await answer(tester);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });
  });

  group('switching is not used', () {
    testWidgets('for the first load', (tester) async {
      api.gate = Completer();
      await tester.show(builder(c.items[1]));
      expect(find.text('loading'), findsOneWidget);
      await answer(tester);
      await tester.finish(c);
    });

    testWidgets('for a source that has data already', (tester) async {
      await tester.show(
        Column(children: [builder(c.items[1]), builder(c.items[2])]),
      );
      await tester.pumpAndSettle();
      await tester.show(
        Column(children: [builder(c.items[2]), builder(c.items[1])]),
      );
      expect(find.textContaining('old'), findsNothing);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('for a reload of the same source', (tester) async {
      await tester.show(builder(c.feed));
      await tester.pumpAndSettle();
      api.gate = Completer();
      c.feed.refresh(()).ignore();
      await tester.pump();
      await tester.pump();
      expect(find.text('feed'), findsOneWidget);
      await answer(tester);
      await tester.finish(c);
    });

    testWidgets('after the new source failed, nor for its retry', (
      tester,
    ) async {
      final c = ShopController(
        api,
        config: const TrooperConfig(retryPolicy: RetryPolicy.none()),
      );
      await tester.show(builder(c.items[1]));
      await tester.pumpAndSettle();
      api
        ..gate = Completer()
        ..failure = 'offline';
      await tester.show(builder(c.items[2]));
      expect(find.text('old item 1'), findsOneWidget);
      await answer(tester);
      expect(find.text('offline'), findsOneWidget);
      api
        ..gate = Completer()
        ..failure = null;
      await tester.tap(find.text('offline'));
      await tester.pump();
      await tester.pump();
      expect(find.text('loading'), findsOneWidget);
      await answer(tester);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });
  });

  group('switching never keeps data that is gone:', () {
    testWidgets('clear() while the new parameter loads', (tester) async {
      await change(
        tester,
        c.search.withParams((term: 'a')),
        c.search.withParams((term: 'b')),
      );
      c.clear();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('old'), findsNothing);
      expect(find.text('loading'), findsOneWidget);
      await answer(tester);
      expect(find.text('search b'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('clear() while the new key loads', (tester) async {
      await change(tester, c.items[1], c.items[2]);
      c.clear();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('old'), findsNothing);
      await answer(tester);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('the old key is removed', (tester) async {
      await change(tester, c.items[1], c.items[2]);
      c.items.removeKey(1).ignore();
      await tester.streamsClose();
      expect(find.text('loading'), findsOneWidget);
      await answer(tester);
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('the controller of the old data is disposed', (tester) async {
      final next = ShopController(api);
      await change(tester, c.feed, next.feed);
      c.dispose().ignore();
      await tester.streamsClose();
      expect(find.textContaining('old'), findsNothing);
      expect(find.text('loading'), findsOneWidget);
      await answer(tester);
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(next);
    });

    testWidgets('a scope replaces its controller', (tester) async {
      Widget app(String user) => TrooperScope(
        key: ValueKey(user),
        create: (_) => ShopController(api),
        child: Navigator(
          key: _navigator,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (context) =>
                builder(context.trooper<ShopController>().feed),
          ),
        ),
      );
      await tester.show(app('Ann'));
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      api.gate = Completer();
      await tester.show(app('Bob'));
      await tester.streamsClose();
      expect(find.text('loading'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await answer(tester);
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });
  });

  testWidgets('switching can be added and removed at any time', (tester) async {
    Widget plain(int id) => TrooperBuilder(
      c.items[id],
      data: text,
      loading: (_) => const Text('loading'),
    );
    await change(tester, c.items[1], c.items[2]);
    await tester.show(plain(2));
    expect(find.text('loading'), findsOneWidget);
    await tester.show(plain(3));
    await tester.show(builder(c.items[3]));
    expect(find.text('loading'), findsOneWidget);
    await answer(tester);
    expect(find.text('item 3'), findsOneWidget);
    await tester.finish(c);
  });
}

final _navigator = GlobalKey<NavigatorState>();

class _ListController extends TrooperController {
  _ListController(this.api);
  final FakeApi api;

  late final _page = query<String, ({({String genre}) filter, int page})>(
    namespace: 'books',
    fetch: (p) => api('${p.filter.genre} ${p.page}'),
    config: const TrooperConfig.noCache(),
  );
  late final books = loadMore<String, ({String genre}), int>(
    source: _page,
    initialPageParam: 1,
    nextPageParam: (last, all) => null,
  );
}

class _StoredController extends TrooperController {
  _StoredController(this.api);
  final FakeApi api;

  late final search = query<String, ({String term})>(
    namespace: 'search',
    fetch: (p) => api('search ${p.term}'),
    codec: TrooperCodec.string,
    config: TrooperConfig(storage: InMemoryStorageBackend()),
  );
}
