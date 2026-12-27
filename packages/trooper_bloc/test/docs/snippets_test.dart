import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../../example/main.dart';
import 'snippets.dart';

void main() {
  // #region testing
  group('SearchTubit', () {
    late FakeAccessor<List<String>, ({String query})> results;

    setUp(() => results = FakeAccessor());

    blocTest<SearchTubit, SearchState>(
      'shows the results',
      build: () => SearchTubit(results),
      act: (tubit) => results.emitData(['Dart']),
      expect: () => [
        isA<SearchFound>().having((s) => s.items, 'items', ['Dart']),
      ],
    );

    blocTest<SearchTubit, SearchState>(
      'shows an error',
      build: () => SearchTubit(results),
      act: (tubit) => results.emitError('offline'),
      expect: () => [isA<SearchFailed>()],
    );

    blocTest<SearchTubit, SearchState>(
      'starts a search',
      build: () => SearchTubit(results),
      act: (tubit) => tubit.search('Dart'),
      verify: (_) => expect(results.triggerCount, 1),
    );
  });
  // #endregion

  test('FeedTloc loads the first page and the next one', () async {
    final source =
        QueryTrooper<List<String>, ({({String category}) filter, int page})>(
          namespace: 'articles',
          fetch: (p) async => ['${p.filter.category} ${p.page}'],
          config: const TrooperConfig.noCache(),
        );
    final feed = LoadMore(
      source: source,
      initialPageParam: 1,
      nextPageParam: (last, all) => all.length < 2 ? all.length + 1 : null,
    );
    final tloc = FeedTloc(feed);
    await pumpEventQueue();
    expect(tloc.state.articles, ['tech 1']);

    tloc.add(const FeedEndReached());
    await pumpEventQueue();
    expect(tloc.state.articles, ['tech 1', 'tech 2']);
    expect(tloc.state.hasMore, isFalse);
    await tloc.close();
    await feed.dispose();
    await source.dispose();
  });

  test('a failed refresh can keep the data on screen', () async {
    final api = LectureApi();
    final controller = LectureController(api);
    final tubit = OfflineLectureTubit(controller, '1');
    await tubit.stream.firstWhere((s) => s is LectureLoaded);

    api.isOffline = true;
    await expectLater(controller.lectures['1'].refresh(()), throwsA(anything));
    await pumpEventQueue();

    expect(tubit.state, isA<LectureLoaded>());
    await tubit.close();
    await controller.dispose();
  });

  testWidgets('the quick start shows the lecture', (tester) async {
    final controller = LectureController(LectureApi());
    await tester.pumpWidget(MaterialApp(home: lecturePage(controller)));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Lecture 42'), findsOneWidget);
  });
}
