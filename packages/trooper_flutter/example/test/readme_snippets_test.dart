import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/quick_start.dart' as quick_start;
import 'package:trooper_flutter_example/readme_snippets.dart';

void main() {
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  testWidgets('quick start', (tester) async {
    quick_start.main();
    await tester.pumpAndSettle();
    expect(find.text('Quote number 1'), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Quote number 2'), findsOneWidget);
    await close(tester);
  });

  testWidgets('mutation', (tester) async {
    final api = LibraryApi()..isOnline = false;
    final library = LibraryController(api);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (home) {
            context = home;
            return const Text('home');
          },
        ),
      ),
    );
    showDialog<void>(
      context: context,
      builder: (_) =>
          PublishButton(library, review: const (text: 'Good', stars: 4)),
    ).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Publish'));
    await tester.pump(const Duration(seconds: 1));
    api.isOnline = true;
    await tester.pump();
    expect(find.text('No connection'), findsOneWidget);
    await tester.tap(find.text('Publish'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(PublishButton), findsNothing);
    library.dispose().ignore();
    await close(tester);
  });

  testWidgets('one key loads again after a mutation', (tester) async {
    final c = ReviewController(LibraryApi());
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (final id in [1, 2])
              TrooperBuilder(c.reviews[id], data: (_, r) => Text('$id: $r')),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    c.addReview((bookId: 1, review: (text: 'Good', stars: 4))).ignore();
    while (c.reviews[1].current().isLoading == false) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.reviews[2].current().isLoading, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('Good'), findsOneWidget);
    c.dispose().ignore();
    await close(tester);
  });

  testWidgets('sources, state and builder', (tester) async {
    final api = LibraryApi();
    await tester.pumpWidget(
      TrooperScope(
        create: (_) => LibraryController(api),
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                final library = context.trooper<LibraryController>();
                return Column(
                  children: [
                    titles(library, 1),
                    ReviewSummary(library.reviews[1]),
                    ArchivePage(api),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('1 reviews'), findsOneWidget);
    expect(find.text('20 books'), findsOneWidget);
    await close(tester);
  });

  testWidgets('listener', (tester) async {
    final controller = SessionController();
    await tester.pumpWidget(SessionApp(controller));
    expect(find.text('Please log in'), findsOneWidget);
    controller.login('Ann');
    await tester.pumpAndSettle();
    expect(find.text('Welcome'), findsOneWidget);
    controller.logout();
    await tester.pumpAndSettle();
    expect(find.text('Please log in'), findsOneWidget);
    controller.dispose().ignore();
    await close(tester);
  });
}
