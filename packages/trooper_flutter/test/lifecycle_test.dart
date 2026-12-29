import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import 'helpers/controllers.dart';

/// Scope, builder and core together: a user leaves the app and comes back.
void main() {
  late FakeApi api;
  late StreamController<bool> online;

  setUp(() {
    api = FakeApi();
    online = StreamController();
    addTearDown(() => online.close());
  });

  Widget app() => MaterialApp(
    home: TrooperScope.builder(
      online: online.stream,
      create: (_) => ShopController(
        api,
        config: const TrooperConfig(
          timeToLive: Duration(milliseconds: 1),
          retryPolicy: RetryPolicy.none(),
        ),
      ),
      builder: (context, c) => TrooperBuilder(
        c.feed,
        data: (context, feed) => Text(feed),
        error: (context, error, retry) => Text('$error'),
      ),
    ),
  );

  Future<void> leaveAndReturn(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(minutes: 1));
    // Freshness is measured with the real clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  testWidgets('outdated data loads again and stays visible meanwhile', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    api
      ..answers['feed'] = 'new feed'
      ..gate = Completer();
    await leaveAndReturn(tester);
    await tester.pump();
    expect(find.text('feed'), findsOneWidget);
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('new feed'), findsOneWidget);
    expect(api.requests, ['feed', 'feed']);
    await close(tester);
  });

  testWidgets('a failure waits for the connection, not for the return', (
    tester,
  ) async {
    api.failure = 'offline';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('offline'), findsOneWidget);
    online.add(false);
    for (var i = 0; i < 3; i++) {
      await leaveAndReturn(tester);
      await tester.pumpAndSettle();
    }
    expect(api.requests, ['feed']);

    api.failure = null;
    online.add(true);
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    expect(api.requests, ['feed', 'feed']);
    await close(tester);
  });
}
