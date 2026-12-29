import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/controllers.dart';

class UserController extends TrooperController {
  UserController(this.user);
  final String user;
  late final feed = query<String, ()>(
    namespace: 'feed',
    fetch: (_) async => 'feed of $user',
  );
}

void main() {
  late List<String> log;
  setUp(() => log = []);

  void lifecycle(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  testWidgets('resumes when the app comes back from detached', (tester) async {
    await tester.pumpWidget(
      TrooperScope(
        create: (_) => LoggingController(log),
        child: const SizedBox(),
      ),
    );
    lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await tester.pump(const Duration(seconds: 10));
    // What the engine reports when an Android activity is destroyed and opened
    // again while the engine lives on. The framework adds nothing in between,
    // see ServicesBinding._generateStateTransitions.
    lifecycle(tester, [
      AppLifecycleState.paused,
      AppLifecycleState.detached,
      AppLifecycleState.resumed,
    ]);
    await tester.pump();
    expect(log, ['c.init', 'c.pause', 'c.resume']);
  });

  for (final (name, hasKey) in [('without', false), ('with', true)]) {
    testWidgets('a scope per user $name a navigatorKey shows the new user', (
      tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      Widget app(String user) => TrooperScope(
        key: ValueKey(user),
        create: (_) => UserController(user),
        child: MaterialApp(
          navigatorKey: hasKey ? navigatorKey : null,
          home: Builder(
            builder: (context) => TrooperBuilder(
              context.trooper<UserController>().feed,
              data: (_, feed) => Text(feed),
            ),
          ),
        ),
      );
      await tester.pumpWidget(app('Ann'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(app('Bob'));
      await tester.pumpAndSettle();
      final texts = tester.widgetList<Text>(find.byType(Text));
      final shown = [for (final text in texts) text.data];
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
      expect(shown, ['feed of Bob']);
    });
  }

  testWidgets('a pushed page with a scope per user behaves the same', (
    tester,
  ) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    Widget page(BuildContext context) => TrooperBuilder(
      context.trooper<UserController>().feed,
      data: (_, feed) => Text(feed),
    );
    Widget app(String user) => TrooperScope(
      key: ValueKey(user),
      create: (_) => UserController(user),
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: const Text('home'),
        routes: {'/feed': page},
      ),
    );
    await tester.pumpWidget(app('Ann'));
    navigatorKey.currentState!.pushNamed('/feed').ignore();
    await tester.pumpAndSettle();
    expect(find.text('feed of Ann'), findsOneWidget);
    await tester.pumpWidget(app('Bob'));
    await tester.pumpAndSettle();
    final stillAnn = find.text('feed of Ann').evaluate().length;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
    expect(stillAnn, 0);
  });

  testWidgets('a reconnect recovers a passed-on controller once', (
    tester,
  ) async {
    final online = StreamController<bool>();
    addTearDown(online.close);
    await tester.pumpWidget(
      TrooperScope.builder(
        online: online.stream,
        create: (_) => LoggingController(log),
        // Like a route that got the controller with TrooperScope.value.
        builder: (_, c) => TrooperScope.value(c, child: const SizedBox()),
      ),
    );
    online
      ..add(false)
      ..add(true);
    await tester.pump();
    expect(log, ['c.init', 'c.recover']);
  });

  testWidgets('a value scope that leaves does not leave it paused', (
    tester,
  ) async {
    final controller = LoggingController(
      log,
      pauseTakes: const Duration(seconds: 1),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TrooperScope.value(
        controller,
        pauseAfter: const Duration(seconds: 10),
        child: const SizedBox(),
      ),
    );
    lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await tester.pump(const Duration(seconds: 10));
    lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    expect(log, ['c.pause', 'c.resume']);
  });

  testWidgets('a create that throws leaves no online subscription', (
    tester,
  ) async {
    final online = StreamController<bool>();
    // Nobody listens in the end, so do not wait for it.
    addTearDown(() => online.close().ignore());
    await tester.pumpWidget(
      TrooperScope<LoggingController>(
        online: online.stream,
        create: (_) => throw StateError('no database'),
        child: const SizedBox(),
      ),
    );
    expect(tester.takeException(), isStateError);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(online.hasListener, isFalse);
  }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

  testWidgets('a scope per user works with a stored online stream', (
    tester,
  ) async {
    final online = StreamController<bool>();
    addTearDown(online.close);
    Widget app(String user) => TrooperScope(
      key: ValueKey(user),
      online: online.stream,
      create: (_) => LoggingController(log, name: user),
      child: const SizedBox(),
    );
    await tester.pumpWidget(app('Ann'));
    await tester.pumpWidget(app('Bob'));
    expect(tester.takeException(), isNull);
  }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

  testWidgets('an online stream that cannot be listened to is only reported', (
    tester,
  ) async {
    final online = StreamController<bool>();
    addTearDown(online.close);
    online.stream.listen((_) {}).cancel().ignore();
    await tester.pumpWidget(
      TrooperScope(
        online: online.stream,
        create: (_) => LoggingController(log),
        child: const Text('app', textDirection: TextDirection.ltr),
      ),
    );
    expect(tester.takeException(), isStateError);
    expect(find.text('app'), findsOneWidget);
  });

  testWidgets('MultiTrooperScope with an optional controller', (tester) async {
    Widget app({required bool isAdmin}) => MultiTrooperScope(
      create: [
        (_) => AuthController(log),
        if (isAdmin) (_) => UserController('admin'),
        (context) => FeedController(log, context.trooper()),
      ],
      child: Builder(
        builder: (context) => Text(
          context.trooper<FeedController>().name,
          textDirection: TextDirection.ltr,
        ),
      ),
    );
    await tester.pumpWidget(app(isAdmin: true));
    expect(find.text('feed'), findsOneWidget);
    await tester.pumpWidget(app(isAdmin: false));
    expect(tester.takeException(), isNull);
    expect(find.text('feed'), findsOneWidget);
  }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());
}
