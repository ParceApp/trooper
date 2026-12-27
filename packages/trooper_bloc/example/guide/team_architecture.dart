// The feature described in docs/guide/team-architecture.md: one article list,
// split into API, data, state and UI.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

// #region api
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
// #endregion

// #region contract
/// The contract between the data team and the UI team.
abstract interface class ArticleData {
  Accessor<List<Article>, ()> get articles;

  Future<void> publish(String title);
}
// #endregion

// #region data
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
// #endregion

// #region state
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
// #endregion

// #region ui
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
// #endregion

class DemoArticleApi implements ArticleApi {
  final _articles = [const Article(id: 1, title: 'Hello Trooper')];

  @override
  Future<List<Article>> latest() async => List.of(_articles);

  @override
  Future<Article> create(String title) async {
    final article = Article(id: _articles.length + 1, title: title);
    _articles.add(article);
    return article;
  }
}

// #region wiring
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

// #endregion
