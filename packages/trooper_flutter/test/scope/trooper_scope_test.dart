import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/src/scope/controller_lifecycle.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/controllers.dart';

void main() {
  final log = <String>[];
  setUp(log.clear);

  group('ownership', () {
    testWidgets('creates once, initializes and disposes', (tester) async {
      var created = 0;
      Widget scope(String text) => TrooperScope(
        create: (_) {
          created++;
          return LoggingController(log);
        },
        child: Text(text, textDirection: TextDirection.ltr),
      );
      await tester.pumpWidget(scope('a'));
      await tester.pumpWidget(scope('b'));
      expect(find.text('b'), findsOneWidget);
      expect(created, 1);
      expect(log, ['c.init']);

      await tester.pumpWidget(const SizedBox());
      expect(log, ['c.init', 'c.dispose']);
    });

    testWidgets('a new key gives a new controller and new widgets', (
      tester,
    ) async {
      Widget scope(String user) => TrooperScope(
        key: ValueKey(user),
        create: (_) => AuthController(log, user: user),
        child: const _UserFromInitState(),
      );
      await tester.pumpWidget(scope('Ann'));
      expect(find.text('Ann'), findsOneWidget);
      await tester.pumpWidget(scope('Bob'));
      expect(find.text('Bob'), findsOneWidget);
      expect(log, ['auth.init', 'auth.init', 'auth.dispose']);
    });

    testWidgets('.value neither initializes, pauses nor disposes', (
      tester,
    ) async {
      final controller = LoggingController(log);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        TrooperScope.value(controller, child: const SizedBox()),
      );
      _hide(tester);
      await tester.pump(const Duration(minutes: 1));
      _show(tester);
      await tester.pumpWidget(const SizedBox());
      expect(log, isEmpty);
    });

    testWidgets('.value with another controller rebuilds the subtree', (
      tester,
    ) async {
      final ann = AuthController(log);
      final bob = AuthController(log, user: 'Bob');
      addTearDown(ann.dispose);
      addTearDown(bob.dispose);
      await tester.pumpWidget(
        TrooperScope.value(ann, child: const _UserFromInitState()),
      );
      await tester.pumpWidget(
        TrooperScope.value(bob, child: const _UserFromInitState()),
      );
      expect(find.text('Bob'), findsOneWidget);
    });

    testWidgets('.builder passes the typed controller', (tester) async {
      await tester.pumpWidget(
        TrooperScope.builder(
          create: (_) => AuthController(log),
          builder: (context, auth) =>
              Text(auth.user, textDirection: TextDirection.ltr),
        ),
      );
      expect(find.text('Ann'), findsOneWidget);
    });

    testWidgets('a failing hook is reported and the app keeps running', (
      tester,
    ) async {
      await tester.pumpWidget(
        TrooperScope(
          create: (_) => _FailingController(),
          child: const Text('alive', textDirection: TextDirection.ltr),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isStateError);
      expect(find.text('alive'), findsOneWidget);
    });
  });

  group('MultiTrooperScope', () {
    testWidgets('later controllers use earlier ones; disposes in reverse', (
      tester,
    ) async {
      await tester.pumpWidget(
        MultiTrooperScope(
          create: [
            (_) => AuthController(log),
            (context) => FeedController(log, context.trooper()),
          ],
          child: Builder(
            builder: (context) => Text(
              context.trooper<FeedController>().auth.user,
              textDirection: TextDirection.ltr,
            ),
          ),
        ),
      );
      expect(find.text('Ann'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(log, ['auth.init', 'feed.init', 'feed.dispose', 'auth.dispose']);
    });
  });

  group('context.trooper()', () {
    testWidgets('finds a fake by its supertype', (tester) async {
      late FeedController found;
      await tester.pumpWidget(
        TrooperScope(
          create: (_) => FakeFeedController(),
          child: Builder(
            builder: (context) {
              found = context.trooper();
              return const SizedBox();
            },
          ),
        ),
      );
      expect(found, isA<FakeFeedController>());
    });

    testWidgets('the closest scope wins', (tester) async {
      await tester.pumpWidget(
        TrooperScope(
          create: (_) => AuthController(log),
          child: TrooperScope(
            create: (_) => AuthController(log, user: 'Bob'),
            child: const _UserFromInitState(),
          ),
        ),
      );
      expect(find.text('Bob'), findsOneWidget);
    });

    testWidgets('works in dialogs, sheets and menus', (tester) async {
      late BuildContext page;
      await tester.pumpWidget(_pageWithScope(log, (context) => page = context));

      showDialog<void>(
        context: page,
        builder: (context) => Text('dialog ${_user(context)}'),
      ).ignore();
      await tester.pumpAndSettle();
      expect(find.text('dialog Ann'), findsOneWidget);
      Navigator.of(page).pop();
      await tester.pumpAndSettle();

      showModalBottomSheet<void>(
        context: page,
        builder: (context) => Text('sheet ${_user(context)}'),
      ).ignore();
      await tester.pumpAndSettle();
      expect(find.text('sheet Ann'), findsOneWidget);
    });

    testWidgets('explains a missing scope', (tester) async {
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            context.trooper<AuthController>();
            return const SizedBox();
          },
        ),
      );
      expect(
        tester.takeException(),
        isFlutterError.having(
          (e) => '$e',
          'message',
          allOf(
            contains('No AuthController found'),
            contains('TrooperScope(create: (context) => AuthController(...)'),
          ),
        ),
      );
    });

    testWidgets('explains a controller of another route', (tester) async {
      late BuildContext page;
      await tester.pumpWidget(_pageWithScope(log, (context) => page = context));
      Navigator.of(page)
          .push(
            MaterialPageRoute<void>(builder: (context) => Text(_user(context))),
          )
          .ignore();
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isFlutterError.having(
          (e) => '$e',
          'message',
          contains('TrooperScope.value(controller'),
        ),
      );
    });

    testWidgets('explains a forgotten type', (tester) async {
      await tester.pumpWidget(
        TrooperScope(
          create: (_) => AuthController(log),
          child: Builder(
            builder: (context) {
              final controller = context.trooper();
              return Text('$controller');
            },
          ),
        ),
      );
      expect(
        tester.takeException(),
        isFlutterError.having(
          (e) => '$e',
          'message',
          contains('without a controller type'),
        ),
      );
    });
  });

  group('app lifecycle', () {
    Widget scope({
      Duration? pauseAfter = const Duration(seconds: 10),
      Duration? pauseTakes,
      Stream<bool>? online,
      Widget child = const SizedBox(),
    }) => TrooperScope(
      create: (_) => LoggingController(log, pauseTakes: pauseTakes),
      pauseAfter: pauseAfter,
      online: online,
      child: child,
    );

    testWidgets('pauses after the delay and resumes', (tester) async {
      await tester.pumpWidget(scope());
      _hide(tester);
      await tester.pump(const Duration(seconds: 9));
      expect(log, ['c.init']);
      await tester.pump(const Duration(seconds: 1));
      expect(log, ['c.init', 'c.pause']);
      _show(tester);
      await tester.pump();
      expect(log, ['c.init', 'c.pause', 'c.resume']);
    });

    testWidgets('a short trip to another app changes nothing', (tester) async {
      await tester.pumpWidget(scope());
      _hide(tester);
      await tester.pump(const Duration(seconds: 5));
      _show(tester);
      await tester.pump(const Duration(minutes: 1));
      expect(log, ['c.init']);
    });

    testWidgets('losing focus alone does not pause', (tester) async {
      await tester.pumpWidget(scope());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(minutes: 1));
      _show(tester);
      await tester.pump();
      expect(log, ['c.init']);
    });

    testWidgets('pauseAfter: null never pauses', (tester) async {
      await tester.pumpWidget(scope(pauseAfter: null));
      _hide(tester);
      await tester.pump(const Duration(hours: 1));
      _show(tester);
      await tester.pump();
      expect(log, ['c.init']);
    });

    testWidgets('resume waits for a pause that is still running', (
      tester,
    ) async {
      await tester.pumpWidget(scope(pauseTakes: const Duration(seconds: 1)));
      _hide(tester);
      await tester.pump(const Duration(seconds: 10));
      _show(tester);
      await tester.pump();
      expect(log, ['c.init', 'c.pause']);
      await tester.pump(const Duration(seconds: 1));
      expect(log, ['c.init', 'c.pause', 'c.resume']);
    });

    testWidgets('catches up on the pause if the system froze the app', (
      tester,
    ) async {
      final controller = LoggingController(log);
      addTearDown(controller.dispose);
      var now = DateTime(2026);
      final lifecycle = ControllerLifecycle(
        controller,
        pauseAfter: const Duration(seconds: 10),
        now: () => now,
      );
      addTearDown(() => lifecycle.dispose(resumes: false));
      _hide(tester);
      // No timer fires while iOS suspends the app.
      now = now.add(const Duration(minutes: 5));
      _show(tester);
      await tester.pump();
      expect(log, ['c.pause', 'c.resume']);
    });

    testWidgets('an error in the online stream is reported', (tester) async {
      final online = StreamController<bool>();
      addTearDown(online.close);
      await tester.pumpWidget(scope(online: online.stream));
      online.addError('no plugin');
      await tester.pump();
      expect(tester.takeException(), 'no plugin');
    });

    testWidgets('recovers when the device is online again', (tester) async {
      final online = StreamController<bool>();
      addTearDown(online.close);
      await tester.pumpWidget(
        scope(
          online: online.stream,
          // The inner scope uses the signal of the outer one.
          child: TrooperScope(
            create: (_) => LoggingController(log, name: 'inner'),
            child: const SizedBox(),
          ),
        ),
      );
      online.add(true);
      await tester.pump();
      expect(log, ['c.init', 'inner.init']);
      online
        ..add(false)
        ..add(true);
      await tester.pump();
      expect(log, ['c.init', 'inner.init', 'c.recover', 'inner.recover']);
    });

    testWidgets('a rebuild with a new stream keeps the first one', (
      tester,
    ) async {
      final online = StreamController<bool>.broadcast();
      addTearDown(online.close);
      Widget app() => scope(online: online.stream.map((value) => value));
      await tester.pumpWidget(app());
      online.add(false);
      await tester.pump();
      await tester.pumpWidget(app());
      online.add(true);
      await tester.pump();
      expect(log, ['c.init', 'c.recover']);
    });

    testWidgets('recovery waits until the app is visible', (tester) async {
      final online = StreamController<bool>();
      addTearDown(online.close);
      await tester.pumpWidget(scope(online: online.stream));
      _hide(tester);
      await tester.pump(const Duration(seconds: 10));
      online
        ..add(false)
        ..add(true);
      await tester.pump();
      expect(log, ['c.init', 'c.pause']);
      _show(tester);
      await tester.pump();
      expect(log, ['c.init', 'c.pause', 'c.resume', 'c.recover']);
    });
  });
}

void _hide(WidgetTester tester) => [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
].forEach(tester.binding.handleAppLifecycleStateChanged);

void _show(WidgetTester tester) => [
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
].forEach(tester.binding.handleAppLifecycleStateChanged);

String _user(BuildContext context) => context.trooper<AuthController>().user;

Widget _pageWithScope(
  List<String> log,
  void Function(BuildContext context) onBuild,
) => MaterialApp(
  home: Scaffold(
    body: TrooperScope(
      create: (_) => AuthController(log),
      child: Builder(
        builder: (context) {
          onBuild(context);
          return const SizedBox();
        },
      ),
    ),
  ),
);

class _UserFromInitState extends StatefulWidget {
  const _UserFromInitState();

  @override
  State<_UserFromInitState> createState() => _UserFromInitStateState();
}

class _UserFromInitStateState extends State<_UserFromInitState> {
  late final String user = _user(context);

  @override
  Widget build(BuildContext context) =>
      Text(user, textDirection: TextDirection.ltr);
}

class _FailingController extends TrooperController {
  @override
  void onInit() => throw StateError('no database');
}
