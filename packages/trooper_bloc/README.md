# trooper_bloc

Blocs and cubits whose state comes from [Trooper](https://pub.dev/packages/trooper) data.

Trooper loads, caches and refreshes your data. `trooper_bloc` turns it into the state of a
screen: name the resources a bloc depends on, and describe the state for the data they
hold. You need no stream subscriptions, no loading flags and no `try`/`catch` around requests.

- Works with `BlocProvider`, `BlocBuilder`, `BlocObserver` and `bloc_test` as usual.
- Combines several resources without showing a half-updated state.
- Keeps data on screen while it refreshes in the background.
- Reports wrong parameters while you type, not when the app runs.

## Install

```yaml
dependencies:
  flutter_bloc: ^9.1.1
  trooper_bloc: ^1.0.0
```

`trooper_bloc` exports everything from `package:trooper/trooper.dart`. For `BlocProvider` and
`BlocBuilder`, import `package:flutter_bloc/flutter_bloc.dart`.

## Quick start

This is the lecture page from [`example/main.dart`](example/main.dart), which you can run.

**1. Describe the data.** The controller knows how to load it. No widget or bloc does.

<!-- snippet: packages/trooper_bloc/example/main.dart#data -->
```dart
class Lecture {
  const Lecture({required this.title, required this.room});
  final String title;
  final String room;
}

class LectureController extends TrooperController {
  LectureController(this.api);
  final LectureApi api;

  late final lectures = keyedQuery<String, Lecture, ()>(
    namespace: 'lectures',
    fetch: (id, _) => api.lecture(id),
  );

  late final bookmarks = local<Set<String>>(
    namespace: 'bookmarks',
    initialValue: const {},
  );
}
```

**2. Describe what the screen can show.**

<!-- snippet: packages/trooper_bloc/example/main.dart#state -->
```dart
sealed class LectureState {
  const LectureState();
}

final class LectureLoading extends LectureState {
  const LectureLoading();
}

final class LectureLoaded extends LectureState {
  const LectureLoaded(this.lecture, {required this.isBookmarked});
  final Lecture lecture;
  final bool isBookmarked;
}

final class LectureFailed extends LectureState {
  const LectureFailed(this.error);
  final Object error;
}
```

**3. Connect both in a `Tubit`**, a cubit that watches data.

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

`watch` loads the data. When it arrives or changes, `matchSources` runs again. Return
`.handled` after emitting a state. Return `.unhandled` for everything else, and
`trooper_bloc` calls `onAnyError` if a source failed, or `onAnyLoading` if one is still
loading.

**4. Show it** with a normal `BlocProvider` and `BlocBuilder`:

<!-- snippet: packages/trooper_bloc/test/docs/snippets.dart#provide_tubit -->
```dart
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
```

## Which method do I need?

| I want to | Write |
|---|---|
| load a resource and show it | `watch(controller.settings)` |
| load one entry of a keyed resource | `watch(controller.lectures[id])` |
| load it with a parameter | `watch(controller.lectures[id].withParams((language: 'de')))` |
| show what something else loads, for example a search | `observe(controller.search)` |
| reload after pull-to-refresh | `controller.settings.trigger((), forceRefresh: true)` |
| reload after a write | `invalidateOnSuccess: [settings]` on the mutation |
| delete everything on logout | `controller.clear()` |
| follow another entry in the same bloc | `unwatch(lecture)`, then `lecture = watch(controller.lectures[other])` |
| run `matchSources` again, for example after a filter in the bloc changed | `rederive()` |

`watch` uses cached data that is still fresh, and several blocs that watch the same resource
share one request. `observe` never sends a request.

`()` is the empty parameter: the resource needs no further input. A resource with a parameter
does not fit into `watch` until you fill it in with `withParams`, so a forgotten or misspelled
parameter is a compile error.

### Key or parameter?

- A **key** says *which* object: `lectures[1]` and `lectures[2]` are two lectures, each with its
  own state. IDs are keys.
- A **parameter** says *how* to request it, such as a language, a filter or a page. All parameters
  of an object share one state, so the data of a new parameter replaces the old data.

If two values can be on screen at the same time, make them keys.

## Tloc: when you want events

A `Tloc` is the same as a `Tubit`, but a bloc. Its events extend `TlocEvent`:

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

Register the handlers in `handlers()`, not in the constructor:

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

Start with a `Tubit`. Choose a `Tloc` if you need event transformers such as `debounce`, or a
log of what the user did.

## One-off effects

A snackbar or a navigation happens once and does not belong in the state. Declare the
effects, add the mixin `Effects` to a `Tloc` or `Tubit`, and call `emitEffect` as above:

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

Handle them in the widget tree:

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

Effects are not stored. If nobody listens at that moment, the effect is dropped.

## Load on demand

A search has nothing to load until the user types. `observe` it and load with `trigger`:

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

`trigger` reports errors through the state. `get` and `refresh` return a future that throws,
so use them only where you handle the error.

## Endless lists

A `LoadMore` feed is watched like any other resource:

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

## Refreshing and being offline

A background refresh changes the source to `DataRefreshing`. That is a `DataLoaded`, so
`case DataLoaded(:final data)` keeps matching and the content stays on screen. To show a small
progress bar meanwhile, read `isRefreshing` in the same pattern.

A refresh that fails changes the source to `DataError`, and `onAnyError` decides what to show.
`DataError` still carries the previous data. Match it to keep showing that data:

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

If old data must not be shown, set `stalePolicy: StalePolicy.discardStaleOnRefresh` on the
resource. The source is then `DataLoading` during a refresh, and `staleData` is `null` if it fails.

## What you can rely on

- **Consistent data.** During one run of `matchSources`, `source.state` does not change, even
  after an `await`.
- **Current data in handlers.** Outside of `matchSources`, `source.state` is always the latest
  state, also right after `set` or `await refresh`.
- **The newest data wins.** If a source changes while an async `matchSources` waits, a new run
  starts, and the old one can no longer emit states or effects.
- **One run per change.** Sources that change together lead to one run, not one each.
- **Errors do not crash the bloc.** An exception in `matchSources` is reported to
  `BlocObserver.onError` and passed to `onAnyError`.
- **Closing is safe.** After `close()`, `emit` and `emitEffect` of a `Tubit` do nothing, so a
  method that still waits for a request does not throw. `add` on a closed `Tloc` throws, as on
  every `Bloc`.

To stop updating while the app is in the background, call `pause()` and `resume()`. A resumed
bloc shows the current data at once and skips what happened in between.

## Testing

`package:trooper_bloc/testing.dart` contains `FakeAccessor` and `FakeKeyedAccessor`. A fake
shows the state you give it and counts calls. Let your bloc take an `Accessor`, and it accepts
both the real resource and the fake:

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

In `testWidgets`, close blocs with `addTearDown(bloc.close)`. `await bloc.close()` never
returns there, because the test clock is stopped. This applies to every bloc.

## Common mistakes

| Symptom | Cause |
|---|---|
| The screen keeps loading | `observe` never loads. Use `watch`, or call `trigger`. |
| A whole collection stays empty | `controller.lectures` has no request of its own. Watch the entries, such as `controller.lectures[id]`. |
| A source changes, but nothing happens | It is missing in `sources`. `late final` fields are created when they are first read. |
| `LateInitializationError` | `sources` or `matchSources` uses a field that the constructor body sets. Set it in the initializer list or as `this.field`. |
| Uncaught exception after a refresh | `refresh` throws if the request fails. Use `trigger((), forceRefresh: true)`. |

## Versions

`trooper` and `trooper_bloc` share the same major version. Symbols are removed only in a major
release, after having been `@Deprecated` for at least one minor release. See the
[deprecation policy](https://github.com/ParceApp/trooper#versioning--deprecation).

Extend `Tloc`, `Tubit` and `TlocEvent`; do not `implements` them, because minor releases can add
members. States derived by a `Tloc` reach `BlocObserver` through an internal event.

## License

MIT, see [LICENSE](LICENSE).
