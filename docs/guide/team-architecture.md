# Team architecture: API, data, state, UI

Trooper is meant to give a team clear seams, so people can work on one part without knowing
the others. This guide builds one feature, an article list, in four layers. It uses
`trooper_bloc`; the first two layers only need `trooper`.

| Layer | Knows | Does not know |
| :--- | :--- | :--- |
| API | HTTP, GraphQL, the database | caching, screens |
| Data (`TrooperController`) | what is cached, how long, what a write invalidates | screens |
| State (`Tubit` / `Tloc`) | which screen state follows from which data | the API, the cache |
| UI (widgets) | screen states | everything below the state layer |

The complete code is in
[`team_architecture.dart`](../../packages/trooper_bloc/example/guide/team_architecture.dart).

## Install

You need Flutter 3.47 or newer.

`trooper_bloc` is not on pub.dev yet. Because it depends on `trooper`, you have to say where
both come from:

```yaml
dependencies:
  flutter_bloc: ^9.1.1
  trooper_bloc:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper_bloc

dependency_overrides:
  trooper:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper
```

## API layer

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#api -->
```dart
class Article {
  const Article({required this.id, required this.title});

  final int id;
  final String title;
}

/// API layer: how to talk to the server. No caching, no state.
abstract interface class ArticleApi {
  Future<List<Article>> latest();

  Future<Article> create(String title);
}
```

## The contract

Agree on this first. After that the data layer and the screens can be built at the same time.

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#contract -->
```dart
/// The contract between the data team and the UI team.
abstract interface class ArticleData {
  Accessor<List<Article>, ()> get articles;

  Future<void> publish(String title);
}
```

`Accessor<T, P>` is the read side of a query, stream or local value: watch it, get it, refresh
it. It does not say where the data comes from, so the data team can replace a query with a
push stream without touching the screens.

## Data layer

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#data -->
```dart
/// Data layer: what is cached, for how long, and what a write invalidates.
class ArticleController extends TrooperController implements ArticleData {
  ArticleController(this._api);

  final ArticleApi _api;

  @override
  late final articles = query<List<Article>, ()>(
    namespace: 'articles',
    fetch: (_) => _api.latest(),
    config: const TrooperConfig(timeToLive: Duration(minutes: 5)),
  );

  late final _create = mutation<Article, ({String title})>(
    namespace: 'create_article',
    action: (param) => _api.create(param.title),
    invalidateOnSuccess: [articles],
  );

  @override
  Future<void> publish(String title) async {
    await _create((title: title));
    await articles.refresh(());
  }
}
```

All decisions about freshness are here: five minutes of cache, and creating an article
invalidates the list. No screen has to remember that.

## State layer

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#state -->
```dart
sealed class ArticlesState {
  const ArticlesState();
}

final class ArticlesLoading extends ArticlesState {
  const ArticlesLoading();
}

final class ArticlesLoaded extends ArticlesState {
  const ArticlesLoaded(this.articles, {required this.isRefreshing});

  final List<Article> articles;
  final bool isRefreshing;
}

final class ArticlesFailed extends ArticlesState {
  const ArticlesFailed(this.message);

  final String message;
}

/// State layer: turns data states into screen states.
class ArticlesTubit extends Tubit<ArticlesState> {
  ArticlesTubit(this._data) : super(const ArticlesLoading());

  final ArticleData _data;

  late final _articles = watch(_data.articles, eager: true);

  @override
  List<Watched<Object?>> get sources => [_articles];

  @override
  MatchResult matchSources(Emit<ArticlesState> emit) {
    switch (_articles.state) {
      case DataLoaded(:final data, :final isRefreshing):
        emit(ArticlesLoaded(data, isRefreshing: isRefreshing));
        return .handled;
      default:
        return .unhandled;
    }
  }

  @override
  void onAnyLoading(Emit<ArticlesState> emit) => emit(const ArticlesLoading());

  @override
  void onAnyError(
    Object error,
    StackTrace? stackTrace,
    Emit<ArticlesState> emit,
  ) => emit(ArticlesFailed('$error'));

  Future<void> reload() => _data.articles.refresh(());
}
```

- `watch` connects the `Tubit` to the data. Every change calls `matchSources`.
- Return `.handled` when you emitted a state. Return `.unhandled` to let `onAnyError` or
  `onAnyLoading` decide.
- A background refresh is still `DataLoaded`, so the list stays on screen.
- Declare watched sources as `late final` fields and list them in `sources`. Do not assign
  them inside the `sources` getter.

Use a `Tloc` with events instead of a `Tubit` when you want a log of what the user did.

## UI layer

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#ui -->
```dart
/// UI layer: renders screen states. It never sees the API or the cache.
class ArticlesView extends StatelessWidget {
  const ArticlesView({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ArticlesTubit, ArticlesState>(
      builder: (context, state) => switch (state) {
        ArticlesLoading() => const Center(child: CircularProgressIndicator()),
        ArticlesFailed(:final message) => Center(child: Text(message)),
        ArticlesLoaded(:final articles, :final isRefreshing) => Column(
          children: [
            if (isRefreshing) const LinearProgressIndicator(),
            Expanded(
              child: ListView(
                children: [
                  for (final article in articles)
                    ListTile(title: Text(article.title)),
                ],
              ),
            ),
          ],
        ),
      },
    );
  }
}
```

## Wiring

<!-- snippet: packages/trooper_bloc/example/guide/team_architecture.dart#wiring -->
```dart
void main() {
  // The app owns the controller and therefore the cache. Screens only borrow it.
  final controller = ArticleController(DemoArticleApi());

  runApp(
    MaterialApp(
      home: BlocProvider(
        create: (_) => ArticlesTubit(controller),
        child: const Scaffold(body: ArticlesView()),
      ),
    ),
  );
}
```

One controller per feature, created above the screens that use it, so they share one cache.
Whoever creates a controller disposes it.

## Working in parallel and testing

The UI team does not have to wait for the data layer:

<!-- snippet: packages/trooper_bloc/test/guide/team_architecture_test.dart#fake -->
```dart
/// The UI team can work with this before the data layer exists.
class FakeArticleData implements ArticleData {
  // Declare the concrete type, so tests can call emitData() and friends.
  @override
  final FakeAccessor<List<Article>, ()> articles = FakeAccessor();

  @override
  Future<void> publish(String title) async {}
}
```

<!-- snippet: packages/trooper_bloc/test/guide/team_architecture_test.dart#fake_test -->
```dart
test('shows the articles the data layer delivers', () async {
  final data = FakeArticleData();
  final tubit = ArticlesTubit(data);

  data.articles.emitData(const [Article(id: 1, title: 'First')]);
  await pumpEventQueue();

  expect(tubit.state, isA<ArticlesLoaded>());

  await tubit.close();
  await data.articles.close();
});
```

The data team tests the controller with a fake `ArticleApi`, without any widget or BLoC.
