import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

void main() {
  late FakeApi api;
  late ShopController c;

  /// Three pages with [size] items each.
  void answer(int size) {
    for (var page = 1; page <= 3; page++) {
      api.answers['page $page'] = [
        for (var i = 1; i <= size; i++) 'p$page item $i',
      ];
    }
  }

  setUp(() {
    api = FakeApi();
    c = ShopController(api);
  });

  Widget list() => TrooperBuilder(
    c.pages,
    data: (context, feed) {
      final items = feed.items;
      return ListView.builder(
        itemCount: items.length + 1,
        itemBuilder: (context, index) => index < items.length
            ? SizedBox(height: 100, child: Text(items[index]))
            : LoadMoreFooter(c.pages, end: const Text('the end')),
      );
    },
  );

  testWidgets('loads the next page when the end becomes visible', (
    tester,
  ) async {
    answer(20);
    await tester.show(list());
    await tester.pumpAndSettle();
    expect(api.requests, ['page 1']);

    api.gate = Completer();
    await tester.dragUntilVisible(
      find.byType(DefaultLoadingView),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await tester.pump();
    expect(api.requests, ['page 1', 'page 2']);
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(api.requests, ['page 1', 'page 2']);
    expect(c.pages.currentData()!.items, hasLength(40));
    await tester.finish(c);
  });

  testWidgets('goes on until the screen is full, then shows the end', (
    tester,
  ) async {
    answer(1);
    await tester.show(list());
    await tester.pumpAndSettle();
    expect(api.requests, ['page 1', 'page 2', 'page 3']);
    expect(find.text('p3 item 1'), findsOneWidget);
    expect(find.text('the end'), findsOneWidget);
    await tester.finish(c);
  });

  testWidgets('a failed page waits for the retry', (tester) async {
    answer(1);
    await tester.show(list());
    await tester.pump();
    api.failure = 'offline';
    await tester.pumpAndSettle();
    expect(find.byType(DefaultErrorView), findsOneWidget);
    expect(find.text('p1 item 1'), findsOneWidget);
    final requests = api.requests.length;
    await tester.pump(const Duration(seconds: 1));
    expect(api.requests, hasLength(requests));

    api.failure = null;
    await tester.tap(find.byType(GestureDetector));
    await tester.pumpAndSettle();
    expect(find.text('p3 item 1'), findsOneWidget);
    await tester.finish(c);
  });

  testWidgets('a failed refresh offers a retry below the old pages', (
    tester,
  ) async {
    answer(1);
    await tester.show(list());
    await tester.pumpAndSettle();
    api.failure = 'offline';
    await c.pages.reload();
    await tester.pumpAndSettle();
    expect(find.text('p1 item 1'), findsOneWidget);
    expect(find.byType(DefaultErrorView), findsOneWidget);
    api.failure = null;
    await tester.tap(find.byType(GestureDetector));
    await tester.pumpAndSettle();
    expect(find.text('p3 item 1'), findsOneWidget);
    expect(find.text('the end'), findsOneWidget);
    await tester.finish(c);
  });

  testWidgets('at the end of a CustomScrollView it waits for its turn', (
    tester,
  ) async {
    answer(20);
    await tester.show(
      TrooperBuilder(
        c.pages,
        data: (context, feed) => CustomScrollView(
          slivers: [
            SliverList.list(
              children: [
                for (final item in feed.items)
                  SizedBox(height: 100, child: Text(item)),
              ],
            ),
            SliverToBoxAdapter(child: LoadMoreFooter(c.pages)),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.requests, ['page 1']);
    await tester.finish(c);
  });
}
