import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:trooper/testing.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

void main() {
  late FakeApi api;
  late ShopController c;

  setUp(() {
    api = FakeApi();
    c = ShopController(api);
  });

  Widget text(BuildContext context, Object? data) => Text('$data');
  final spinner = find.byType(DefaultLoadingView);
  final retry = find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == 'Retry',
  );

  group('loading', () {
    testWidgets('loads when it appears and shows the data', (tester) async {
      api.gate = Completer();
      await tester.show(TrooperBuilder(c.feed, data: text));
      expect(spinner, findsOneWidget);
      api.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('feed'), findsOneWidget);
      expect(spinner, findsNothing);
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });

    testWidgets('shows cached data at once, without a spinner', (tester) async {
      await c.feed.get(());
      await tester.show(TrooperBuilder(c.feed, data: text));
      expect(find.text('feed'), findsOneWidget);
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });

    testWidgets('refreshes expired data when it appears', (tester) async {
      c = ShopController(
        api,
        config: const TrooperConfig(timeToLive: Duration(milliseconds: 1)),
      );
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpWidget(const SizedBox());
      // The cache reads the real clock.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      api.answers['feed'] = 'new feed';
      await tester.show(TrooperBuilder(c.feed, data: text));
      expect(find.text('feed'), findsOneWidget, reason: 'old data first');
      await tester.pumpAndSettle();
      expect(find.text('new feed'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('a parent that rebuilds loads nothing again', (tester) async {
      c = ShopController(api, config: const TrooperConfig.noCache());
      for (var i = 0; i < 5; i++) {
        await tester.show(
          Column(
            children: [
              TrooperBuilder(c.feed, data: text),
              TrooperBuilder(c.search.withParams((term: 'a')), data: text),
              TrooperBuilder(c.items[1], data: text),
            ],
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(api.requests, ['feed', 'search a', 'item 1']);
      await tester.finish(c);
    });

    testWidgets('many widgets of one source cause one request', (tester) async {
      await tester.show(
        Column(
          children: [
            for (var i = 0; i < 5; i++) TrooperBuilder(c.feed, data: text),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsNWidgets(5));
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });

    testWidgets('follows a changed key and forgets the old data', (
      tester,
    ) async {
      await tester.show(TrooperBuilder(c.items[1], data: text));
      await tester.pumpAndSettle();
      expect(find.text('item 1'), findsOneWidget);
      api.gate = Completer();
      await tester.show(TrooperBuilder(c.items[2], data: text));
      expect(find.text('item 1'), findsNothing);
      expect(spinner, findsOneWidget);
      api.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('item 2'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('follows a changed parameter', (tester) async {
      await tester.show(
        TrooperBuilder(c.search.withParams((term: 'a')), data: text),
      );
      await tester.pumpAndSettle();
      await tester.show(
        TrooperBuilder(c.search.withParams((term: 'b')), data: text),
      );
      expect(find.text('search a'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('search b'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.finish(c);
    });

    testWidgets('shows null as data', (tester) async {
      await tester.show(TrooperBuilder(c.session, data: text));
      expect(find.text('Ann'), findsOneWidget);
      c.session.set(null);
      await tester.pump();
      await tester.pump();
      expect(find.text('null'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('explains a disposed controller', (tester) async {
      c.feed;
      await c.dispose();
      await tester.show(TrooperBuilder(c.feed, data: text));
      expect(tester.takeException(), isStateError);
      await tester.pumpWidget(const SizedBox());
      // Flutter never disposes an element whose initState threw.
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

    testWidgets('keeps the data when the controller is disposed', (
      tester,
    ) async {
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      c.dispose().ignore();
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });
  });

  group('data stays visible', () {
    for (final (name, config) in [
      ('with a cache', const TrooperConfig()),
      ('without a cache', const TrooperConfig.noCache()),
    ]) {
      testWidgets('$name, through two failed refreshes', (tester) async {
        c = ShopController(api, config: config);
        await tester.show(TrooperBuilder(c.feed, data: text));
        await tester.pumpAndSettle();
        api.failure = 'offline';
        for (var i = 0; i < 2; i++) {
          c.feed.reload().ignore();
          await tester.pump();
          expect(find.text('feed'), findsOneWidget, reason: 'refreshing');
          await tester.pump(const Duration(minutes: 1));
          expect(c.feed.current().isError, isTrue);
          expect(find.text('feed'), findsOneWidget, reason: 'failed');
        }
        await tester.finish(c);
      });

      testWidgets('$name, also if the data is null', (tester) async {
        Object? failure;
        final user = QueryTrooper<String?, ()>(
          namespace: 'user',
          fetch: (_) async {
            await Future<void>.delayed(const Duration(seconds: 1));
            if (failure != null) throw failure;
            return null;
          },
          config: config,
        );
        await tester.show(TrooperBuilder(user, data: text));
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text('null'), findsOneWidget);
        failure = 'offline';
        // An error cannot say that the old data was `null`. After it, only the
        // cache knows.
        for (var i = 0; i < (config.hasCache ? 2 : 1); i++) {
          user.reload().ignore();
          await tester.pump();
          await tester.pump();
          expect(find.text('null'), findsOneWidget, reason: 'refreshing');
          await tester.pump(const Duration(minutes: 1));
          expect(user.current().isError, isTrue);
          expect(find.text('null'), findsOneWidget, reason: 'failed');
        }
        await tester.pumpWidget(const SizedBox());
        user.dispose().ignore();
        await tester.pump(const Duration(minutes: 10));
      });
    }

    testWidgets('while an invalidated query loads again', (tester) async {
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      api
        ..gate = Completer()
        ..answers['feed'] = 'new feed';
      c.feed.invalidate();
      await tester.pump();
      expect(find.text('feed'), findsOneWidget);
      api.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('new feed'), findsOneWidget);
      expect(api.requests, ['feed', 'feed']);
      await tester.finish(c);
    });

    testWidgets('but not after clear(), and loads again', (tester) async {
      await tester.show(
        Column(
          children: [
            TrooperBuilder(c.feed, data: text),
            TrooperBuilder(c.items[1], data: text),
          ],
        ),
      );
      await tester.pumpAndSettle();
      api
        ..gate = Completer()
        ..answers['feed'] = 'feed of Bob';
      c.clear();
      await tester.pump();
      await tester.pump();
      expect(find.text('feed'), findsNothing);
      expect(find.text('item 1'), findsNothing);
      api.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('feed of Bob'), findsOneWidget);
      expect(find.text('item 1'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('clear() on logout loads nothing for removed pages', (
      tester,
    ) async {
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      c.clear();
      await tester.show(const Text('login'));
      await tester.pumpAndSettle();
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });
  });

  group('old data is not wanted', () {
    testWidgets('so a reload and its failure hide it', (tester) async {
      final c = ShopController(
        api,
        config: const TrooperConfig(
          stalePolicy: StalePolicy.discardStaleOnRefresh,
        ),
      );
      final states = <StatefulData<String>>[];
      final refreshErrors = <Object>[];
      await tester.show(
        TrooperDefaults(
          onRefreshError: (_, error, _) => refreshErrors.add(error),
          child: Column(
            children: [
              TrooperBuilder(c.feed, data: text),
              TrooperBuilder(
                c.feed.select((feed) => 'part of $feed'),
                data: text,
              ),
              TrooperBuilder(
                c.feed.and(c.session),
                data: (_, both) => Text('${both.$1} and ${both.$2}'),
              ),
              TrooperBuilder.state(
                c.feed,
                builder: (_, state) {
                  states.add(state);
                  return const SizedBox();
                },
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('feed'), findsNWidgets(3));

      api
        ..failure = 'offline'
        ..gate = Completer();
      c.feed.reload().ignore();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('feed'), findsNothing);
      expect(spinner, findsNWidgets(3));
      expect(states.last, isA<DataLoading<String>>());

      api.gate!.complete();
      await tester.pump(const Duration(minutes: 1));
      expect(find.textContaining('feed'), findsNothing);
      expect(retry, findsNWidgets(3));
      expect(states.last.errorOrNull, 'offline');
      expect(states.last.dataOrNull, isNull);
      expect(refreshErrors, isEmpty, reason: 'the page shows the error');

      api.failure = null;
      await tester.tap(retry.first);
      await tester.pumpAndSettle();
      expect(find.textContaining('feed'), findsNWidgets(3));
      await tester.finish(c);
    });
  });

  group('errors', () {
    testWidgets('shows a retry that loads again', (tester) async {
      api.failure = 'offline';
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pump(const Duration(minutes: 1));
      expect(retry, findsOneWidget);
      expect(find.textContaining('offline'), findsOneWidget);
      api.failure = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('own error and loading views win', (tester) async {
      api
        ..failure = 'offline'
        ..gate = Completer();
      await tester.show(
        TrooperBuilder(
          c.feed,
          data: text,
          loading: (_) => const Text('wait'),
          error: (_, error, retry) =>
              TextButton(onPressed: retry, child: Text('failed: $error')),
        ),
      );
      expect(find.text('wait'), findsOneWidget);
      api.gate!.complete();
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('failed: offline'), findsOneWidget);
      api.failure = null;
      await tester.tap(find.text('failed: offline'));
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('an error view with the same source causes no loop', (
      tester,
    ) async {
      c = ShopController(api, config: const TrooperConfig.noCache());
      api.failure = 'offline';
      await tester.show(
        TrooperBuilder(
          c.feed,
          data: text,
          error: (_, _, _) => TrooperBuilder(
            c.feed,
            data: text,
            error: (_, _, _) => const Text('inner'),
          ),
        ),
      );
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('inner'), findsOneWidget);
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });

    testWidgets('a page that opens again tries again', (tester) async {
      c = ShopController(api, config: const TrooperConfig.noCache());
      api.failure = 'offline';
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      await tester.show(const SizedBox());
      api.failure = null;
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });
  });

  group('rebuilds', () {
    testWidgets('equal data causes none', (tester) async {
      final builds = Counter();
      await tester.show(TrooperBuilder(c.feed, data: builds.text()));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        c.feed.reload().ignore();
        await tester.pumpAndSettle();
      }
      expect(api.requests, hasLength(6));
      expect(builds.count, 1);
      await tester.finish(c);
    });

    testWidgets('select() ignores other changes', (tester) async {
      final builds = Counter();
      await tester.show(
        TrooperBuilder(
          c.cart.select((cart) => cart.length),
          data: builds.text(),
        ),
      );
      c.cart.set(['a']);
      await tester.pumpAndSettle();
      c.cart.set(['b']);
      await tester.pumpAndSettle();
      expect(find.text('1'), findsOneWidget);
      expect(builds.count, 2);
      await tester.finish(c);
    });

    testWidgets('select() runs once per data, also if it builds a new list', (
      tester,
    ) async {
      final builds = Counter();
      var runs = 0;
      await tester.show(
        TrooperBuilder(
          c.feed.select((feed) {
            runs++;
            return feed.split('');
          }),
          data: builds.text(),
        ),
      );
      await tester.pumpAndSettle();
      api.gate = Completer();
      c.feed.reload().ignore();
      await tester.pumpAndSettle();
      expect(c.feed.current().isRefreshing, isTrue);
      expect(builds.count, 1);
      expect(runs, 1);
      api.gate!.complete();
      await tester.pumpAndSettle();
      await tester.finish(c);
    });

    testWidgets('select() uses the closure of the latest build', (
      tester,
    ) async {
      c.cart.set(['a', 'b']);
      for (final index in [0, 1]) {
        await tester.show(
          TrooperBuilder(c.cart.select((cart) => cart[index]), data: text),
        );
      }
      expect(find.text('b'), findsOneWidget);
      await tester.finish(c);
    });
  });

  group('and()', () {
    testWidgets('waits for both and passes them on, typed', (tester) async {
      await tester.show(
        TrooperBuilder(
          c.user.and(c.items[1]).and(c.cart),
          data: (context, all) {
            final ((user, item), cart) = all;
            return Text('$user, $item, ${cart.length}');
          },
        ),
      );
      expect(spinner, findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('user, item 1, 0'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('retry repeats only what failed', (tester) async {
      await c.user.get(());
      api.failure = 'offline';
      await tester.show(TrooperBuilder(c.user.and(c.feed), data: text));
      await tester.pump(const Duration(minutes: 1));
      expect(retry, findsOneWidget);
      api
        ..failure = null
        ..requests.clear();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text('(user, feed)'), findsOneWidget);
      expect(api.requests, ['feed']);
      await tester.finish(c);
    });
  });

  group('.state', () {
    testWidgets('passes every state and never loses data', (tester) async {
      final states = <String>[];
      await tester.show(
        TrooperBuilder.state(
          c.feed,
          builder: (context, state) {
            states.add(switch (state) {
              DataRefreshing(:final data) => 'refreshing $data',
              DataLoaded(:final data) => 'loaded $data',
              DataError(staleData: final data?) => 'failed, but $data',
              DataError(:final error) => 'failed: $error',
              DataLoading() => 'loading',
              DataInitial() => 'initial',
            });
            return const SizedBox();
          },
        ),
      );
      await tester.pumpAndSettle();
      api.failure = 'offline';
      for (var i = 0; i < 2; i++) {
        api.gate = Completer();
        c.feed.reload().ignore();
        await tester.pumpAndSettle();
        api.gate!.complete();
        await tester.pump(const Duration(minutes: 1));
      }
      expect(states, [
        'loading',
        'loaded feed',
        'refreshing feed',
        'failed, but feed',
        'refreshing feed',
        'failed, but feed',
      ]);
      await tester.finish(c);
    });
  });

  group('defaults', () {
    testWidgets('fit wherever a sliver is needed', (tester) async {
      api.gate = Completer();
      Widget page() => CustomScrollView(
        slivers: [
          TrooperBuilder(
            c.feed,
            data: (_, feed) => SliverToBoxAdapter(child: Text(feed)),
          ),
          SliverPadding(
            padding: EdgeInsets.zero,
            sliver: TrooperBuilder(
              c.user,
              data: (_, user) => SliverToBoxAdapter(child: Text(user)),
            ),
          ),
          SliverMainAxisGroup(
            slivers: [
              TrooperBuilder(
                c.items[1],
                data: (_, item) => SliverToBoxAdapter(child: Text(item)),
              ),
            ],
          ),
          SliverToBoxAdapter(child: TrooperBuilder(c.items[2], data: text)),
          SliverList.list(children: [TrooperBuilder(c.items[3], data: text)]),
        ],
      );
      await tester.show(page());
      expect(tester.takeException(), isNull);
      expect(spinner, findsNWidgets(5));
      api.gate!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final data in ['feed', 'user', 'item 1', 'item 2', 'item 3']) {
        expect(find.text(data), findsOneWidget);
      }
      await tester.finish(c);
    });

    testWidgets('failed defaults fit into slivers too', (tester) async {
      api.failure = 'offline';
      await tester.show(
        CustomScrollView(
          slivers: [
            TrooperBuilder(
              c.feed,
              data: (_, feed) => SliverToBoxAdapter(child: Text(feed)),
            ),
          ],
        ),
      );
      await tester.pump(const Duration(minutes: 1));
      expect(tester.takeException(), isNull);
      expect(retry, findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('come from TrooperDefaults, nested ones win', (tester) async {
      final feed = FakeAccessor<String, ()>();
      final user = FakeAccessor<String, ()>();
      await tester.pumpWidget(
        TrooperDefaults(
          loading: (_) => const Text('outer loading'),
          error: (_, error, _) => Text('outer $error'),
          child: MaterialApp(
            home: Column(
              children: [
                TrooperBuilder(feed, data: text),
                TrooperDefaults(
                  loading: (_) => const Text('inner loading'),
                  child: TrooperBuilder(user, data: text),
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('outer loading'), findsOneWidget);
      expect(find.text('inner loading'), findsOneWidget);
      user.emitError('no');
      await tester.pumpAndSettle();
      expect(find.text('outer no'), findsOneWidget);
    });

    testWidgets('report a failed refresh once per failure', (tester) async {
      final reports = <String>[];
      await tester.pumpWidget(
        TrooperDefaults(
          onRefreshError: (context, error, retry) {
            reports.add('$error');
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('$error'),
                action: SnackBarAction(label: 'again', onPressed: retry),
              ),
            );
          },
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  TrooperBuilder(c.feed, data: text),
                  TrooperBuilder(c.feed, data: text),
                  TrooperBuilder(c.feed.select((f) => f.length), data: text),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      api.failure = 'offline';
      c.feed.reload().ignore();
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(reports, ['offline']);
      expect(find.text('feed'), findsNWidgets(2));

      await tester.tap(find.text('again'));
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(reports, ['offline', 'offline']);
      await tester.finish(c);
    });

    testWidgets('a first load that fails is no refresh', (tester) async {
      final reports = <Object>[];
      final feed = FakeAccessor<String, ()>();
      await tester.pumpWidget(
        TrooperDefaults(
          onRefreshError: (_, error, _) => reports.add(error),
          child: MaterialApp(home: TrooperBuilder(feed, data: text)),
        ),
      );
      feed.emitError('no');
      await tester.pumpAndSettle();
      expect(reports, isEmpty);
    });
  });

  group('two parameters on one query', () {
    testWidgets('are reported in debug mode', (tester) async {
      await tester.show(
        Column(
          children: [
            TrooperBuilder(c.search.withParams((term: 'a')), data: text),
            TrooperBuilder(c.search.withParams((term: 'b')), data: text),
          ],
        ),
      );
      expect(
        tester.takeException(),
        isFlutterError.having(
          (e) => '$e',
          'message',
          allOf(contains('two parameters'), contains('keyedQuery')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.finish(c);
    });

    testWidgets('are fine for keys, equal parameters and a joint switch', (
      tester,
    ) async {
      for (final term in ['a', 'b']) {
        await tester.show(
          Column(
            children: [
              TrooperBuilder(c.search.withParams((term: term)), data: text),
              TrooperBuilder(
                c.search.withParams((term: term)).select((s) => s.length),
                data: text,
              ),
              TrooperBuilder(c.items[1], data: text),
              TrooperBuilder(c.items[2], data: text),
              TrooperBuilder(c.feed, data: text),
              TrooperBuilder(c.feed.withParams(()), data: text),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('search $term'), findsOneWidget);
      }
      await tester.finish(c);
    });
  });
}
