// A lecture page: loads a lecture, shows it while it refreshes, survives being
// offline and lets the user set a bookmark.
//
// Run it with `flutter run -t example/main.dart` after
// `flutter create --platforms=web .`, or copy it into an app of your own.
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

// ---------------------------------------------------------------------------
// Data: what exists and how to load it
// ---------------------------------------------------------------------------

// #region data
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

  late final bookmarks = local<Set<String>, ()>(
    namespace: 'bookmarks',
    initialValue: const {},
  );
}
// #endregion

/// Stands in for your server.
class LectureApi {
  bool isOffline = false;
  int _calls = 0;

  Future<Lecture> lecture(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (isOffline) throw Exception('No connection');
    return Lecture(title: 'Lecture $id', room: 'Room ${++_calls}');
  }
}

// ---------------------------------------------------------------------------
// State: what the screen shows
// ---------------------------------------------------------------------------

// #region state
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
// #endregion

// ---------------------------------------------------------------------------
// Variant 1: a Tubit, called through methods
// ---------------------------------------------------------------------------

// #region tubit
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
// #endregion

// ---------------------------------------------------------------------------
// Variant 2: a Tloc, called through events, with one-off effects
// ---------------------------------------------------------------------------

// #region events
sealed class LectureEvent extends TlocEvent {
  const LectureEvent();
}

final class LectureRefreshed extends LectureEvent {
  const LectureRefreshed();
}

final class LectureBookmarkToggled extends LectureEvent {
  const LectureBookmarkToggled();
}
// #endregion

// #region effects
sealed class LectureEffect {
  const LectureEffect();
}

final class ShowMessage extends LectureEffect {
  const ShowMessage(this.text);
  final String text;
}
// #endregion

// #region tloc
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
        (),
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
// #endregion

// ---------------------------------------------------------------------------
// UI: plain flutter_bloc
// ---------------------------------------------------------------------------

void main() => runApp(LectureApp(LectureController(LectureApi())));

class LectureApp extends StatelessWidget {
  const LectureApp(this.controller, {super.key});
  final LectureController controller;

  // #region provide
  @override
  Widget build(BuildContext context) => MaterialApp(
    home: BlocProvider(
      create: (_) => LectureTloc(controller, '42'),
      child: const LecturePage(),
    ),
  );
  // #endregion
}

class LecturePage extends StatelessWidget {
  const LecturePage({super.key});

  @override
  Widget build(BuildContext context) {
    final tloc = context.read<LectureTloc>();
    final api = tloc.controller.api;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trooper BLoC'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => tloc.add(const LectureRefreshed()),
          ),
          IconButton(
            tooltip: 'Toggle connection',
            icon: const Icon(Icons.wifi_off),
            onPressed: () => api.isOffline = !api.isOffline,
          ),
        ],
      ),
      body: const LectureView(),
    );
  }
}

// #region view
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

// #endregion
