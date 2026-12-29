import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../example/main.dart';

void main() {
  testWidgets('the example loads, refreshes, bookmarks and shows errors', (
    tester,
  ) async {
    final controller = LectureController(LectureApi());
    addTearDown(controller.dispose);

    await tester.pumpWidget(LectureApp(controller));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Room 1'), findsOneWidget);

    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(find.text('Room 1'), findsOneWidget, reason: 'stays visible');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Room 2'), findsOneWidget);

    await tester.tap(find.byTooltip('Bookmark'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    expect(find.text('Bookmark added'), findsOneWidget);

    await tester.tap(find.byTooltip('Toggle connection'));
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.textContaining('No connection'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });

  test('LectureTubit derives the same states', () async {
    final controller = LectureController(LectureApi());
    final tubit = LectureTubit(controller, '7');
    expect(tubit.state, isA<LectureLoading>());

    final loaded = await tubit.stream.firstWhere((s) => s is LectureLoaded);
    expect((loaded as LectureLoaded).lecture.room, 'Room 1');

    tubit.refresh();
    await tubit.stream.firstWhere(
      (s) => s is LectureLoaded && s.lecture.room == 'Room 2',
    );
    await tubit.close();
    await controller.dispose();
  });
}
