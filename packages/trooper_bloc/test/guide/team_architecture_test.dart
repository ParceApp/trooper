// Keeps the example of docs/guide/team-architecture.md working.
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';

import '../../example/guide/team_architecture.dart';

// #region fake
/// The UI team can work with this before the data layer exists.
class FakeArticleData implements ArticleData {
  // Declare the concrete type, so tests can call emitData() and friends.
  @override
  final FakeAccessor<List<Article>, ()> articles = FakeAccessor();

  @override
  Future<void> publish(String title) async {}
}
// #endregion

void main() {
  // #region fake_test
  test('shows the articles the data layer delivers', () async {
    final data = FakeArticleData();
    final tubit = ArticlesTubit(data);

    data.articles.emitData(const [Article(id: 1, title: 'First')]);
    await pumpEventQueue();

    expect(tubit.state, isA<ArticlesLoaded>());

    await tubit.close();
    await data.articles.close();
  });
  // #endregion

  test('publish reloads the list', () async {
    final controller = ArticleController(DemoArticleApi());
    final tubit = ArticlesTubit(controller);
    await pumpEventQueue();

    await controller.publish('Second');
    await pumpEventQueue();

    final state = tubit.state;
    expect(state, isA<ArticlesLoaded>());
    expect((state as ArticlesLoaded).articles, hasLength(2));

    await tubit.close();
    await controller.dispose();
  });
}
