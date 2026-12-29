import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:trooper/testing.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

class PostController extends TrooperController {
  // Created in the zone of the test.
  late final Completer<void> gate = Completer();
  Object? failure;

  late final like = mutation<String, ({int id})>(
    namespace: 'like',
    action: (p) => _answer('liked ${p.id}'),
  );
  late final unlike = mutation<String, ({int id})>(
    namespace: 'unlike',
    action: (p) => _answer('unliked ${p.id}'),
  );

  Future<String> _answer(String text) async {
    await gate.future;
    if (failure case final failure?) throw failure;
    return text;
  }
}

void main() {
  late FakeApi api;
  late ShopController c;
  setUp(() {
    api = FakeApi();
    c = ShopController(api);
  });
  Widget text(BuildContext context, Object? data) => Text('$data');

  void answer(int size) {
    for (var page = 1; page <= 3; page++) {
      api.answers['page $page'] = [
        for (var i = 1; i <= size; i++) 'p$page item $i',
      ];
    }
  }

  group('mutation builder', () {
    late PostController posts;
    late List<String> log;
    setUp(() {
      posts = PostController();
      log = [];
    });

    // The button follows an optimistic update, so it changes during the run.
    Widget button({required bool isLiked}) => TrooperMutationBuilder(
      isLiked ? posts.unlike : posts.like,
      onSuccess: (_, result) =>
          log.add('${isLiked ? 'unlike' : 'like'} button: $result'),
      onError: (_, error) =>
          log.add('${isLiked ? 'unlike' : 'like'} button: $error'),
      builder: (_, state, run) => TextButton(
        onPressed: () => run((id: 1)),
        child: Text(
          '${isLiked ? 'unlike' : 'like'} ${switch (state) {
            DataInitial() => 'ready',
            DataLoading() => 'busy',
            DataError() => 'failed',
            DataLoaded() => 'done',
          }}',
        ),
      ),
    );

    testWidgets('a result never goes to the callback of another mutation', (
      tester,
    ) async {
      await tester.show(button(isLiked: false));
      await tester.tap(find.byType(TextButton));
      await tester.show(button(isLiked: true));
      posts.gate.complete();
      await tester.pumpAndSettle();
      await tester.finish(posts);
      expect(log, isNot(contains('unlike button: liked 1')));
    });

    testWidgets('the state of one mutation is not shown for another', (
      tester,
    ) async {
      posts
        ..failure = 'offline'
        ..gate.complete();
      await tester.show(button(isLiked: false));
      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      expect(find.text('like failed'), findsOneWidget);
      await tester.show(button(isLiked: true));
      final label = tester.widget<Text>(find.byType(Text)).data;
      await tester.finish(posts);
      expect(label, 'unlike ready');
    });
  });

  group('footer', () {
    Widget list(Widget Function() footer) => TrooperBuilder(
      c.pages,
      data: (context, feed) => CustomScrollView(
        slivers: [
          SliverList.list(
            children: [
              for (final item in feed.items)
                SizedBox(height: 50, child: Text(item)),
            ],
          ),
          footer(),
        ],
      ),
    );

    for (final (name, loading) in <(String, TrooperLoadingBuilder?)>[
      ('default', null),
      ('empty', (_) => const SizedBox.shrink()),
    ]) {
      testWidgets('loads the next pages with $name loading widget', (
        tester,
      ) async {
        answer(2);
        await tester.show(
          list(
            () => SliverToBoxAdapter(
              child: LoadMoreFooter(c.pages, loading: loading),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final requests = [...api.requests];
        await tester.finish(c);
        expect(requests, ['page 1', 'page 2', 'page 3']);
      });
    }

    testWidgets('works directly in the slivers of a CustomScrollView', (
      tester,
    ) async {
      answer(2);
      await tester.show(list(() => LoadMoreFooter(c.pages)));
      final error = tester.takeException();
      await tester.pumpAndSettle();
      final later = tester.takeException();
      await tester.finish(c);
      expect(error ?? later, isNull);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

    testWidgets('in a reverse list and a grid', (tester) async {
      answer(1);
      await tester.show(
        TrooperBuilder(
          c.pages,
          data: (context, feed) => GridView.count(
            reverse: true,
            crossAxisCount: 2,
            children: [
              for (final item in feed.items) Text(item),
              LoadMoreFooter(c.pages),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final requests = [...api.requests];
      await tester.finish(c);
      expect(requests, ['page 1', 'page 2', 'page 3']);
    });

    testWidgets('does not load while offstage or on a hidden route', (
      tester,
    ) async {
      answer(2);
      await tester.show(
        Offstage(
          child: list(() => SliverToBoxAdapter(child: LoadMoreFooter(c.pages))),
        ),
      );
      await tester.pumpAndSettle();
      final requests = [...api.requests];
      await tester.finish(c);
      expect(requests, ['page 1']);
    });

    testWidgets('follows another feed', (tester) async {
      answer(1);
      final other = ShopController(api);
      await tester.show(
        Column(
          children: [
            TrooperBuilder(c.pages, data: (_, f) => Text('${f.items.length}')),
            LoadMoreFooter(c.pages),
          ],
        ),
      );
      await tester.pumpAndSettle();
      api.requests.clear();
      await tester.show(
        Column(
          children: [
            TrooperBuilder(
              other.pages,
              data: (_, f) => Text('n${f.items.length}'),
            ),
            LoadMoreFooter(other.pages, end: const Text('end')),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final requests = [...api.requests];
      final n = find.text('n3').evaluate().length;
      final end = find.text('end').evaluate().length;
      c.dispose().ignore();
      await tester.finish(other);
      expect((n, end), (1, 1));
      expect(requests, ['page 1', 'page 2', 'page 3']);
    });
  });

  group('defaults', () {
    testWidgets('the error view fits into a small box', (tester) async {
      final feed = FakeAccessor<String, ()>();
      await tester.show(
        Align(
          child: SizedBox(
            height: 56,
            width: 200,
            child: TrooperBuilder(feed, data: text),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      feed.emitError('offline');
      await tester.pump();
      await tester.pump();
      expect(find.byType(DefaultErrorView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the error view fits into a row', (tester) async {
      final feed = FakeAccessor<String, ()>();
      await tester.show(
        Row(
          children: [
            const Text('News:'),
            TrooperBuilder(feed, data: text),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      feed.emitError('SocketException: ${'a long message ' * 10}');
      await tester.pump();
      await tester.pump();
      expect(find.byType(DefaultErrorView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('work without MaterialApp and Directionality', (tester) async {
      final feed = FakeAccessor<String, ()>();
      await tester.pumpWidget(TrooperBuilder(feed, data: text));
      feed.emitError('offline');
      await tester.pump();
      await tester.pump();
      expect(find.byType(DefaultErrorView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the retry button works with the keyboard', (tester) async {
      final feed = FakeAccessor<String, ()>(
        initialState: const DataError('offline'),
      );
      await tester.show(TrooperBuilder(feed, data: text));
      final semantics = tester.getSemantics(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Retry',
        ),
      );
      expect(
        semantics,
        isSemantics(isButton: true, hasTapAction: true, isFocusable: true),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(feed.refreshCount, 1);
    });

    testWidgets('two queries that fail with one error object', (tester) async {
      c = ShopController(
        api,
        config: const TrooperConfig(retryPolicy: RetryPolicy.none()),
      );
      final retries = <VoidCallback>[];
      await tester.pumpWidget(
        TrooperDefaults(
          onRefreshError: (_, _, retry) => retries.add(retry),
          child: MaterialApp(
            home: Column(
              children: [
                TrooperBuilder(c.feed, data: text),
                TrooperBuilder(c.user, data: text),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Like `throw const OfflineException()`.
      api.failure = 'offline';
      c.feed.reload().ignore();
      c.user.reload().ignore();
      await tester.pumpAndSettle();
      api
        ..failure = null
        ..requests.clear();
      for (final retry in retries) {
        retry();
      }
      await tester.pumpAndSettle();
      final requests = {...api.requests};
      await tester.finish(c);
      expect(requests, {'feed', 'user'});
    });

    testWidgets('no spinner animates on a covered route', (tester) async {
      final feed = FakeAccessor<String, ()>();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: TrooperBuilder(feed, data: text),
        ),
      );
      navigator.currentState!
          .push(MaterialPageRoute<void>(builder: (_) => const Text('top')))
          .ignore();
      await tester.pumpAndSettle();
      expect(find.text('top'), findsOneWidget);
    });
  });

  group('listener', () {
    testWidgets('a new selector is no news', (tester) async {
      final scores = FakeAccessor<Map<String, int>, ()>(
        initialData: {'a': 1, 'b': 2},
      );
      final reports = <int>[];
      Widget page(String tab) => TrooperListener(
        scores.select((s) => s[tab]!),
        onData: (_, score) => reports.add(score),
        child: const SizedBox(),
      );
      await tester.show(page('a'));
      await tester.pumpAndSettle();
      await tester.show(page('b'));
      await tester.pumpAndSettle();
      expect(reports, isEmpty);
      // A refresh starts; nothing is new.
      scores.emitRefreshing({'a': 1, 'b': 2});
      await tester.pumpAndSettle();
      expect(reports, isEmpty);
    });

    testWidgets('new data next to an error is reported', (tester) async {
      final user = FakeAccessor<String, ()>(initialData: 'Ann');
      final cart = FakeAccessor<int, ()>(initialData: 0);
      final reports = <int>[];
      await tester.show(
        TrooperListener(
          user.and(cart),
          onData: (_, both) => reports.add(both.$2),
          child: const SizedBox(),
        ),
      );
      user.emitError('offline', staleData: 'Ann');
      await tester.pumpAndSettle();
      cart.emitData(1);
      await tester.pumpAndSettle();
      user.emitData('Ann');
      await tester.pumpAndSettle();
      expect(reports, [1]);
    });

    testWidgets('a selector that throws at first leaves no listener', (
      tester,
    ) async {
      final cart = FakeAccessor<List<String>, ()>(initialData: []);
      await tester.show(
        TrooperListener(
          cart.select((items) => items.first),
          child: const SizedBox(),
        ),
      );
      tester.takeException();
      await tester.pumpWidget(const SizedBox());
      expect(cart.hasListeners, isFalse);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());
  });
}
