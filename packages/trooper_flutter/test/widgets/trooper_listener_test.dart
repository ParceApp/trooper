import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper/testing.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';

void main() {
  late FakeAccessor<String, ()> source;
  late List<String> log;

  setUp(() {
    source = FakeAccessor(initialData: 'a');
    log = [];
    addTearDown(source.close);
  });

  Widget listener({Accessor<String, ()>? of, Widget? child}) => TrooperListener(
    of ?? source,
    onData: (context, data) => log.add('data $data'),
    onError: (context, error) => log.add('error $error'),
    child: child ?? const SizedBox(),
  );

  testWidgets('reports changes, not what it finds', (tester) async {
    await tester.show(listener());
    await tester.pumpAndSettle();
    expect(log, isEmpty);
    source.emitData('b');
    await tester.pumpAndSettle();
    expect(log, ['data b']);
  });

  testWidgets('a refresh with equal data is no change', (tester) async {
    await tester.show(listener());
    source.emitRefreshing('a');
    await tester.pump();
    source.emitData('a');
    await tester.pumpAndSettle();
    expect(log, isEmpty);
  });

  testWidgets('reports every failure, also with old data', (tester) async {
    await tester.show(listener());
    for (var i = 0; i < 2; i++) {
      source.emitRefreshing('a');
      await tester.pump();
      source.emitError('no', staleData: 'a');
      await tester.pump();
    }
    expect(log, ['error no', 'error no']);
  });

  testWidgets('can navigate and does not rebuild its child', (tester) async {
    var builds = 0;
    await tester.show(
      TrooperListener(
        source,
        onData: (context, _) => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const Text('next')))
            .ignore(),
        child: Builder(
          builder: (_) {
            builds++;
            return const SizedBox();
          },
        ),
      ),
    );
    source.emitData('b');
    await tester.pumpAndSettle();
    expect(find.text('next'), findsOneWidget);
    expect(builds, 1);
  });

  testWidgets('follows another source without reporting its state', (
    tester,
  ) async {
    final other = FakeAccessor<String, ()>(initialData: 'x');
    addTearDown(other.close);
    await tester.show(listener());
    await tester.show(listener(of: other));
    source.emitData('b');
    await tester.pumpAndSettle();
    expect(log, isEmpty);
    expect(source.hasListeners, isFalse);
    other.emitData('y');
    await tester.pumpAndSettle();
    expect(log, ['data y']);
  });
}
