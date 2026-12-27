import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

void main() {
  late FakeApi api;
  late ShopController c;
  late List<String> log;

  setUp(() {
    api = FakeApi();
    c = ShopController(api);
    log = [];
  });

  Widget button(String title) => TrooperMutationBuilder(
    c.save,
    onSuccess: (context, result) => log.add('success $result'),
    onError: (context, error) => log.add('error $error'),
    builder: (context, state, run) => TextButton(
      onPressed: () => run((title: title)),
      child: Text(switch (state) {
        DataInitial() => title,
        DataLoading() => '$title...',
        DataLoaded(:final data) => 'done: $data',
        DataError(:final error) => 'failed: $error',
      }),
    ),
  );

  testWidgets('shows the run and reports success', (tester) async {
    api.gate = Completer();
    await tester.show(button('a'));
    await tester.tap(find.text('a'));
    await tester.pump();
    expect(find.text('a...'), findsOneWidget);
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('done: save a'), findsOneWidget);
    expect(log, ['success save a']);
    await tester.finish(c);
  });

  testWidgets('a failure is state and callback, never an exception', (
    tester,
  ) async {
    api.failure = 'offline';
    await tester.show(button('a'));
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    expect(find.text('failed: offline'), findsOneWidget);
    expect(log, ['error offline']);
    await tester.finish(c);
  });

  testWidgets('a double tap runs once, a later tap runs again', (tester) async {
    api.gate = Completer();
    await tester.show(button('a'));
    await tester.tap(find.byType(TextButton));
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(api.requests, ['save a']);
    api.gate!.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(api.requests, ['save a', 'save a']);
    await tester.finish(c);
  });

  testWidgets('two widgets do not share their state', (tester) async {
    api.gate = Completer();
    await tester.show(Column(children: [button('a'), button('b')]));
    await tester.tap(find.text('a'));
    await tester.pump();
    expect(find.text('a...'), findsOneWidget);
    expect(find.text('b'), findsOneWidget);
    api.gate!.complete();
    await tester.pumpAndSettle();
    await tester.finish(c);
  });

  testWidgets('leaving the page keeps the run but no callback', (tester) async {
    api.gate = Completer();
    await tester.show(button('a'));
    await tester.tap(find.text('a'));
    await tester.show(const SizedBox());
    api.gate!.complete();
    await tester.pumpAndSettle();
    expect(api.requests, ['save a']);
    expect(log, isEmpty);
    await tester.finish(c);
  });

  testWidgets('a cancelled run is no error', (tester) async {
    api.failure = const TrooperCancelledException(message: 'stop');
    await tester.show(button('a'));
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
    expect(log, isEmpty);
    await tester.finish(c);
  });
}
