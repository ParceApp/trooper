import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

Widget text(BuildContext context, Object? data) => Text('$data');

final spinner = find.byType(DefaultLoadingView);

void main() {
  late FakeApi api;

  setUp(() => api = FakeApi());

  /// Shows [child] below a scope that owns the controller.
  Future<void> show(WidgetTester tester, Widget child, {Key? scope}) =>
      tester.pumpWidget(
        TrooperScope(
          key: scope,
          create: (_) => ShopController(api),
          child: MaterialApp(home: Scaffold(body: child)),
        ),
      );

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  group('the controller comes', () {
    testWidgets('from the scope above', (tester) async {
      await show(
        tester,
        TrooperBuilder.of((ShopController c) => c.feed, data: text),
      );
      expect(spinner, findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      expect(api.requests, ['feed']);
      await close(tester);
    });

    testWidgets('from the argument, without a scope', (tester) async {
      final c = ShopController(api);
      await tester.show(
        TrooperBuilder.of((c) => c.feed, controller: c, data: text),
      );
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('from the argument, although there is a scope', (tester) async {
      final other = ShopController(FakeApi()..answers['feed'] = 'other feed');
      await show(
        tester,
        TrooperBuilder.of((c) => c.feed, controller: other, data: text),
      );
      await tester.pumpAndSettle();
      expect(find.text('other feed'), findsOneWidget);
      expect(api.requests, isEmpty);
      await tester.finish(other);
    });

    testWidgets('from a new scope as soon as the old one is replaced', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      // The navigator keeps this page, and nobody else rebuilds it.
      final page = MaterialPageRoute<void>(
        builder: (_) =>
            TrooperBuilder.of((ShopController c) => c.feed, data: text),
      );
      Widget app(String user) => TrooperScope(
        key: ValueKey(user),
        create: (_) => ShopController(api),
        child: MaterialApp(
          navigatorKey: navigator,
          onGenerateRoute: (_) => page,
        ),
      );
      api.answers['feed'] = 'feed of Ann';
      await tester.pumpWidget(app('Ann'));
      await tester.pumpAndSettle();
      expect(find.text('feed of Ann'), findsOneWidget);
      api.answers['feed'] = 'feed of Bob';
      await tester.pumpWidget(app('Bob'));
      await tester.pumpAndSettle();
      expect(find.text('feed of Bob'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('and can change from the scope to the argument and back', (
      tester,
    ) async {
      final other = ShopController(FakeApi()..answers['feed'] = 'other feed');
      Widget builder(ShopController? controller) => TrooperBuilder.of(
        (ShopController c) => c.feed,
        controller: controller,
        data: text,
      );
      await show(tester, builder(null));
      await tester.pumpAndSettle();
      await show(tester, builder(other));
      await tester.pumpAndSettle();
      expect(find.text('other feed'), findsOneWidget);
      await show(tester, builder(null));
      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      await tester.finish(other);
    });
  });

  testWidgets('takes every source that needs no parameter', (tester) async {
    api.answers['page 1'] = ['a', 'b'];
    await show(
      tester,
      Column(
        children: [
          TrooperBuilder.of(
            (ShopController c) => c.items[1],
            data: (_, item) => Text(item.toUpperCase()),
          ),
          TrooperBuilder.of(
            (ShopController c) => c.search.withParams((term: 'a')),
            data: (_, result) => Text(result.toUpperCase()),
          ),
          TrooperBuilder.of(
            (ShopController c) => c.cart.select((cart) => cart.length),
            data: (_, count) => Text('${count + 1} in cart'),
          ),
          TrooperBuilder.of(
            (ShopController c) => c.user.and(c.session),
            data: (_, both) => Text('${both.$1} and ${both.$2}'),
          ),
          TrooperBuilder.of(
            (ShopController c) => c.pages,
            data: (_, pages) => Text('${pages.pages.first.length} on page 1'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    for (final shown in [
      'ITEM 1',
      'SEARCH A',
      '1 in cart',
      'user and Ann',
      '2 on page 1',
    ]) {
      expect(find.text(shown), findsOneWidget);
    }
    await close(tester);
  });

  testWidgets('a parent that rebuilds loads nothing again', (tester) async {
    final counter = Counter();
    for (var i = 0; i < 5; i++) {
      await show(
        tester,
        // A new function in every build, as in an app.
        TrooperBuilder.of(
          (ShopController c) => c.items[1],
          data: counter.text(),
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(find.text('item 1'), findsOneWidget);
    expect(api.requests, ['item 1']);
    await close(tester);
  });

  testWidgets('follows a changed key and uses switching', (tester) async {
    Widget builder(int id) => TrooperBuilder.of(
      (ShopController c) => c.items[id],
      data: text,
      switching: (_, previous) => Text('old $previous'),
    );
    await show(tester, builder(1));
    await tester.pumpAndSettle();
    api.gate = Completer();
    await show(tester, builder(2));
    expect(find.text('old item 1'), findsOneWidget);
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('item 2'), findsOneWidget);
    await close(tester);
  });

  testWidgets('own error and loading views win', (tester) async {
    api
      ..failure = 'offline'
      ..gate = Completer();
    await show(
      tester,
      TrooperBuilder.of(
        (ShopController c) => c.feed,
        data: text,
        loading: (_) => const Text('wait'),
        error: (_, error, retry) =>
            TextButton(onPressed: retry, child: Text('failed: $error')),
      ),
    );
    expect(find.text('wait'), findsOneWidget);
    api.gate!.complete();
    await tester.pump(const Duration(minutes: 1));
    api.failure = null;
    await tester.tap(find.text('failed: offline'));
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    await close(tester);
  });

  testWidgets('.stateOf passes the complete state', (tester) async {
    final states = <String>[];
    await show(
      tester,
      TrooperBuilder.stateOf(
        (ShopController c) => c.feed,
        builder: (_, state) {
          states.add(switch (state) {
            DataLoaded(:final data) => 'loaded ${data.length}',
            DataError(:final error) => 'failed: $error',
            DataLoading() || DataInitial() => 'loading',
          });
          return const SizedBox();
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(states, ['loading', 'loaded 4']);
    await close(tester);
  });

  testWidgets('is a sliver among slivers', (tester) async {
    api.gate = Completer();
    await show(
      tester,
      CustomScrollView(
        slivers: [
          TrooperBuilder.of(
            (ShopController c) => c.feed,
            data: (_, feed) => SliverToBoxAdapter(child: Text(feed)),
          ),
        ],
      ),
    );
    expect(spinner, findsOneWidget);
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('names itself, the controller and the fix without a scope', (
    tester,
  ) async {
    await tester.pumpWidget(
      TrooperBuilder.of((ShopController c) => c.feed, data: text),
    );
    expect(
      tester.takeException(),
      isFlutterError.having(
        (e) => '$e',
        'message',
        allOf(
          contains('No ShopController found above this TrooperBuilder'),
          contains('TrooperScope(create: (context) => ShopController(...)'),
        ),
      ),
    );
  });
}
