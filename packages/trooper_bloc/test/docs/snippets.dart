// Code shown in README.md and SKILL.md. The regions are copied from here, so
// the documentation only contains code that is analyzed and tested.
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../../example/main.dart';

// #region search
class SearchTubit extends Tubit<SearchState> {
  SearchTubit(this.results) : super(const SearchIdle());

  final Accessor<List<String>, ({String query})> results;
  late final found = observe(results);

  @override
  List<Watched<Object?>> get sources => [found];

  void search(String query) => results.trigger((query: query));

  @override
  MatchResult matchSources(Emit<SearchState> emit) {
    switch (found.state) {
      case DataInitial():
        emit(const SearchIdle());
        return .handled;
      case DataLoaded(:final data):
        emit(SearchFound(data));
        return .handled;
      default:
        return .unhandled;
    }
  }

  @override
  void onAnyLoading(Emit<SearchState> emit) => emit(const SearchRunning());

  @override
  void onAnyError(
    Object error,
    StackTrace? stackTrace,
    Emit<SearchState> emit,
  ) => emit(SearchFailed(error));
}
// #endregion

sealed class SearchState {
  const SearchState();
}

final class SearchIdle extends SearchState {
  const SearchIdle();
}

final class SearchRunning extends SearchState {
  const SearchRunning();
}

final class SearchFound extends SearchState {
  const SearchFound(this.items);
  final List<String> items;
}

final class SearchFailed extends SearchState {
  const SearchFailed(this.error);
  final Object error;
}

// #region feed
class FeedTloc extends Tloc<FeedEvent, FeedState> {
  FeedTloc(this.feed) : super(const FeedState());

  final LoadMore<List<String>, ({String category}), int> feed;
  late final pages = watch(feed.withParams((category: 'tech')));

  @override
  List<Watched<Object?>> get sources => [pages];

  @override
  void handlers() {
    on<FeedEndReached>((_, _) => feed.fetchNextPage());
  }

  @override
  MatchResult matchSources(Emit<FeedState> emit) {
    if (pages.state case DataLoaded(:final data)) {
      emit(
        FeedState(
          articles: data.items,
          isLoadingMore: data.isFetchingNextPage,
          hasMore: data.hasNextPage,
          error: data.nextPageError,
        ),
      );
      return .handled;
    }
    return .unhandled;
  }

  @override
  void onAnyLoading(Emit<FeedState> emit) => emit(const FeedState());

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<FeedState> emit) =>
      emit(FeedState(error: error));
}
// #endregion

sealed class FeedEvent extends TlocEvent {
  const FeedEvent();
}

final class FeedEndReached extends FeedEvent {
  const FeedEndReached();
}

final class FeedState {
  const FeedState({
    this.articles = const [],
    this.isLoadingMore = false,
    this.hasMore = true,
    this.error,
  });
  final List<String> articles;
  final bool isLoadingMore;
  final bool hasMore;
  final Object? error;
}

/// Keeps showing the lecture when a refresh fails.
class OfflineLectureTubit extends LectureTubit {
  OfflineLectureTubit(super.controller, super.id);

  // #region stale
  @override
  MatchResult matchSources(Emit<LectureState> emit) {
    switch (lecture.state) {
      case DataLoaded(data: final lecture):
      case DataError(staleData: final lecture?):
        emit(LectureLoaded(lecture, isBookmarked: false));
        return .handled;
      default:
        return .unhandled;
    }
  }

  // #endregion
}

Widget lecturePage(LectureController controller) =>
    // #region provide_tubit
    BlocProvider(
      create: (_) => LectureTubit(controller, '42'),
      child: BlocBuilder<LectureTubit, LectureState>(
        builder: (context, state) => switch (state) {
          LectureLoading() => const CircularProgressIndicator(),
          LectureLoaded(:final lecture) => Text(lecture.title),
          LectureFailed(:final error) => Text('$error'),
        },
      ),
    );
// #endregion
