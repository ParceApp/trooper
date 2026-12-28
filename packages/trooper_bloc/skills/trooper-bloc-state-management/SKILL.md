---
name: trooper-bloc-state-management
description: Builds Flutter blocs and cubits on top of Trooper data with trooper_bloc. Use when writing or reviewing a Tloc, Tubit, watch(), observe(), matchSources(), Effects or TlocEffectListener, or when testing them with FakeAccessor.
---

# Trooper BLoC

`trooper_bloc` derives the state of a bloc or cubit from Trooper resources. Troopers load, cache
and refresh; a `Tloc` or `Tubit` maps their states to a UI state; widgets use plain
`flutter_bloc`.

`package:trooper_bloc/trooper_bloc.dart` exports all of `package:trooper/trooper.dart`. It does
not export `flutter_bloc`: import that for `BlocProvider`, `BlocBuilder` and `Emitter`.

## Rules

1. Put requests in a `TrooperController`, never in a bloc or widget.
2. Declare each source as `late final x = watch(...)` and list it in `sources`. Set everything
   it reads in the initializer list or as `this.field`, because `sources` is read inside the
   super constructor.
3. `watch(accessor)` loads. `observe(accessor)` only listens. Neither takes other arguments.
   To follow another resource later, use a field without `final`: `unwatch(x)`, then
   `x = watch(...)`.
4. A key says which object, and each has its own state: `watch(controller.lectures[id])`. IDs,
   and anything that can be on screen twice, are keys. Do not watch a whole keyed collection:
   nothing loads it.
5. A parameter says how to request the object, such as a language or filter. Bind it with
   `withParams`: `watch(controller.lectures[id].withParams((language: 'de')))`. All parameters
   share one state, and a new one replaces the data. Never pass an ID as a parameter.
6. `matchSources` returns `.handled` after emitting and `.unhandled` otherwise. Its return type
   is `MatchResult`; only async implementations need `Future<MatchResult>`.
7. Do not handle loading and errors in `matchSources`. Return `.unhandled`, and `onAnyError` or
   `onAnyLoading` is called.
8. Match `DataLoaded(:final data)`. `DataRefreshing` is a `DataLoaded`, so content stays visible
   during a refresh.
9. Reload with `trigger(param, forceRefresh: true)`. `get` and `refresh` throw when the request
   fails; in a handler, that becomes an uncaught error.
10. Register handlers in `handlers()`, not in the constructor. Events extend `TlocEvent`.
11. Use `Effects` for snackbars and navigation, not a flag in the state.
12. Extend `Tloc`, `Tubit` and `TlocEvent`; never implement or mock them.
13. Prefer a `Tubit`. Use a `Tloc` when the screen needs events or event transformers.

## Tubit

<!-- snippet: packages/trooper_bloc/example/main.dart#tubit -->
```dart
class LectureTubit extends Tubit<LectureState> {
  LectureTubit(this.controller, this.id) : super(const LectureLoading());

  final LectureController controller;
  final String id;

  late final lecture = watch(controller.lectures[id]);
  late final bookmarks = watch(controller.bookmarks);

  @override
  List<Watched<Object?>> get sources => [lecture, bookmarks];

  @override
  MatchResult matchSources(Emit<LectureState> emit) {
    switch ((lecture.state, bookmarks.state)) {
      case (DataLoaded(data: final lecture), DataLoaded(data: final ids)):
        emit(LectureLoaded(lecture, isBookmarked: ids.contains(id)));
        return .handled;
      default:
        return .unhandled; // continues with onAnyError or onAnyLoading
    }
  }

  @override
  void onAnyLoading(Emit<LectureState> emit) => emit(const LectureLoading());

  @override
  void onAnyError(
    Object error,
    StackTrace? stackTrace,
    Emit<LectureState> emit,
  ) => emit(LectureFailed(error));

  void refresh() => controller.lectures[id].trigger((), forceRefresh: true);
}
```

## Tloc with effects

<!-- snippet: packages/trooper_bloc/example/main.dart#events -->
```dart
sealed class LectureEvent extends TlocEvent {
  const LectureEvent();
}

final class LectureRefreshed extends LectureEvent {
  const LectureRefreshed();
}

final class LectureBookmarkToggled extends LectureEvent {
  const LectureBookmarkToggled();
}
```

<!-- snippet: packages/trooper_bloc/example/main.dart#effects -->
```dart
sealed class LectureEffect {
  const LectureEffect();
}

final class ShowMessage extends LectureEffect {
  const ShowMessage(this.text);
  final String text;
}
```

<!-- snippet: packages/trooper_bloc/example/main.dart#tloc -->
```dart
class LectureTloc extends Tloc<LectureEvent, LectureState>
    with Effects<LectureEffect> {
  LectureTloc(this.controller, this.id) : super(const LectureLoading());

  final LectureController controller;
  final String id;

  late final lecture = watch(controller.lectures[id]);
  late final bookmarks = watch(controller.bookmarks);

  @override
  List<Watched<Object?>> get sources => [lecture, bookmarks];

  @override
  void handlers() {
    on<LectureRefreshed>((event, emit) {
      controller.lectures[id].trigger((), forceRefresh: true);
    });
    on<LectureBookmarkToggled>((event, emit) {
      final ids = bookmarks.dataOrNull ?? const {};
      final isBookmarked = ids.contains(id);
      controller.bookmarks.set(
        isBookmarked ? ids.difference({id}) : {...ids, id},
      );
      emitEffect(
        ShowMessage(isBookmarked ? 'Bookmark removed' : 'Bookmark added'),
      );
    });
  }

  @override
  MatchResult matchSources(Emit<LectureState> emit) {
    switch ((lecture.state, bookmarks.state)) {
      case (DataLoaded(data: final lecture), DataLoaded(data: final ids)):
        emit(LectureLoaded(lecture, isBookmarked: ids.contains(id)));
        return .handled;
      default:
        return .unhandled;
    }
  }

  @override
  void onAnyLoading(Emit<LectureState> emit) => emit(const LectureLoading());

  @override
  void onAnyError(
    Object error,
    StackTrace? stackTrace,
    Emit<LectureState> emit,
  ) => emit(LectureFailed(error));
}
```

## UI

<!-- snippet: packages/trooper_bloc/example/main.dart#view -->
```dart
class LectureView extends StatelessWidget {
  const LectureView({super.key});

  @override
  Widget build(BuildContext context) {
    final tloc = context.read<LectureTloc>();
    return TlocEffectListener<LectureTloc, LectureEffect>(
      onEffect: (context, effect) => switch (effect) {
        ShowMessage(:final text) => ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(text))),
      },
      child: BlocBuilder<LectureTloc, LectureState>(
        builder: (context, state) => switch (state) {
          LectureLoading() => const Center(child: CircularProgressIndicator()),
          LectureFailed(:final error) => Center(child: Text('$error')),
          LectureLoaded(:final lecture, :final isBookmarked) => ListTile(
            title: Text(lecture.title),
            subtitle: Text(lecture.room),
            trailing: IconButton(
              tooltip: 'Bookmark',
              icon: Icon(isBookmarked ? Icons.bookmark : Icons.bookmark_border),
              onPressed: () => tloc.add(const LectureBookmarkToggled()),
            ),
          ),
        },
      ),
    );
  }
}
```

## Load on demand

<!-- snippet: packages/trooper_bloc/test/docs/snippets.dart#search -->
```dart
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
```

## Endless list

<!-- snippet: packages/trooper_bloc/test/docs/snippets.dart#feed -->
```dart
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
```

## Keep data on screen when a refresh fails

<!-- snippet: packages/trooper_bloc/test/docs/snippets.dart#stale -->
```dart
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
```

With `StalePolicy.discardStaleOnRefresh` or `TrooperConfig.noCache()`, `staleData` is `null`.

## Tests

Pass a `FakeAccessor` or `FakeKeyedAccessor` where the bloc expects an `Accessor`. Set its state with
`emitData`, `emitLoading`, `emitRefreshing` and `emitError`; check calls with `triggerCount` and
`lastParameter`.

<!-- snippet: packages/trooper_bloc/test/docs/snippets_test.dart#testing -->
```dart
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
```

- Do not use `seed` in `blocTest`: the sources decide the state. Put the starting data into the
  fake and use `skip` for the states it causes.
- In `testWidgets`, use `addTearDown(bloc.close)`. `await bloc.close()` never returns there.

## Steps for a new screen

1. Add the resource to a `TrooperController`.
2. Write a sealed state with one class per thing the screen can show.
3. Write a `Tubit` with `watch`, `sources`, `matchSources`, `onAnyLoading` and `onAnyError`.
4. Provide it with `BlocProvider` and `switch` over the state in a `BlocBuilder`.
5. Test it with a `FakeAccessor`: loaded, loading and failed.
6. Run `flutter analyze`. A wrong parameter or a missing state shows up there.
