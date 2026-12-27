import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/main.dart';

/// Walks through the app like a user, without mocks: the app only needs its
/// fake server.
void main() {
  late LibraryApi api;

  Future<void> open(WidgetTester tester) async {
    api = LibraryApi();
    await tester.pumpWidget(LibraryApp(api: api));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  final firstBook = find.textContaining('vol. 1', findRichText: false).first;

  testWidgets('scrolls to the last page', (tester) async {
    await open(tester);
    await tester.scrollUntilVisible(
      find.textContaining('vol. 60'),
      600,
      maxScrolls: 200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('vol. 60'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a wish shows up everywhere', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Wish list').first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(
      find.descendant(of: find.byType(Badge), matching: find.text('1')),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('a new review appears without any extra code', (tester) async {
    await open(tester);
    await tester.tap(firstBook);
    await tester.pumpAndSettle();
    expect(find.text('Could not stop reading.'), findsOneWidget);

    await tester.tap(find.text('Write a review'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lovely.');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    // The old reviews stay visible while the new ones load.
    expect(find.text('Could not stop reading.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Lovely.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a failed review keeps the form and the text', (tester) async {
    await open(tester);
    await tester.tap(firstBook);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write a review'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lovely.');
    api.isOnline = false;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('No connection'), findsOneWidget);
    expect(find.text('Lovely.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('offline: old data stays, new data comes with the connection', (
    tester,
  ) async {
    await open(tester);
    api.isOnline = false;
    await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(firstBook, findsOneWidget);
    expect(find.textContaining('Could not refresh'), findsOneWidget);

    await tester.tap(firstBook);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNWidgets(2));

    api.isOnline = true;
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Could not stop reading.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('searches', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'oslo');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('of Oslo'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'xyz');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.textContaining('of Oslo'),
      findsWidgets,
      reason: 'the old results stay until the new ones are there',
    );
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Nothing found.'), findsOneWidget);
    await close(tester);
  });
}
