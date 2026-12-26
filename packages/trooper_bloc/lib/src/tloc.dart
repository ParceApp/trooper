import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meta/meta.dart';
import 'package:trooper_bloc/src/events.dart';
import 'package:trooper_bloc/src/sources/trooper_sources.dart';

/// Base class for reactive BLoCs integrating Trooper data sources with `flutter_bloc`.
///
/// Ensures type-safe state derivation, snapshot-locking against race conditions,
/// and automatic error/loading cascades.
///
/// ### Example:
/// ```dart
/// sealed class LectureEvent extends TlocEvent {
///   const LectureEvent();
/// }
///
/// class LectureRefreshEvent extends LectureEvent {
///   const LectureRefreshEvent();
/// }
///
/// class LectureTloc extends Tloc<LectureEvent, LectureState> {
///   LectureTloc({required this.lectureId}) : super(const LectureLoadingState());
///
///   final String lectureId;
///
///   late final Watched<Lecture> lecture;
///   late final Watched<List<TimetableEntry>> entries;
///
///   @override
///   List<Watched<Object?>> get sources => [
///     lecture = watch(store.lectures[lectureId]),
///     entries = watch(store.timetableEntries[lectureId]),
///   ];
///
///   @override
///   FutureOr<MatchResult> matchSources(Emit<LectureState> emit) {
///     switch ((lecture.state, entries.state)) {
///       case (DataLoaded(data: final l), DataLoaded(data: final e)):
///         emit(LectureLoadedState(lecture: l, timetableEntries: e));
///         return .handled;
///       default:
///         return .unhandled;
///     }
///   }
///
///   @override
///   void onAnyLoading(Emit<LectureState> emit) => emit(const LectureLoadingState());
///
///   @override
///   void onAnyError(Object error, StackTrace? stackTrace, Emit<LectureState> emit) =>
///       emit(LectureErrorState(error));
///
///   @override
///   void handlers() {
///     on<LectureRefreshEvent>((_, _) async {
///       await store.lectures.refreshKey(lectureId);
///       await store.timetableEntries.refreshKey(lectureId);
///     });
///   }
/// }
/// ```
///
/// ### Extending
/// Extend this class; do not `implements` it. Implementing it is not
/// supported, and new members can be added in minor releases.
abstract class Tloc<Event extends TlocEvent, State>
    extends Bloc<TlocEvent, State>
    with TrooperSources<State> {
  /// Creates a [Tloc] initialized with [initialState].
  Tloc(super.initialState) {
    on<TlocSourceUpdateEvent>((event, emit) {
      // Unlike Bloc, also skip the first state if it equals the initial one,
      // so that a cold start does not report loading twice.
      if (event.state != state) emit(event.state as State);
    }, transformer: _applyEveryEvent);
    handlers();
    initializeSources();
  }

  bool _inOnEmit = false;

  /// Hook where developers register their event handlers via `on<E>((event, emit) => ...)`.
  @protected
  void handlers();

  @override
  void add(covariant Event event) {
    super.add(event);
  }

  @protected
  @mustCallSuper
  @override
  void onTransition(Transition<TlocEvent, State> transition) {
    super.onTransition(transition);
    _inOnEmit = true;
  }

  /// Updates the state of the [Tloc].
  ///
  /// When called directly outside of an event handler (e.g. from helper methods or
  /// during source derivation), this dispatches an internal [TlocSourceUpdateEvent]
  /// via [super.add], processing the transition BLoC-conformantly through the event pipeline.
  ///
  /// Ignored once the [Tloc] is closed.
  @override
  void emit(State state) {
    if (_inOnEmit) {
      _inOnEmit = false;
      // ignore: invalid_use_of_visible_for_testing_member
      super.emit(state);
    } else {
      if (!isClosed) {
        super.add(TlocSourceUpdateEvent(state));
      }
    }
  }

  @override
  void triggerSourceEvaluation() {
    if (!isClosed) {
      executeSourceEvaluation(emit);
    }
  }

  @override
  void onSourceException(Object error, StackTrace stackTrace) {
    onError(error, stackTrace);
  }

  /// Pauses watched sources (e.g. when app moves to background).
  void pause() => pauseSources();

  /// Resumes watched sources and evaluates state changes.
  void resume() => resumeSources();

  @override
  @mustCallSuper
  Future<void> close() {
    unawaited(disposeSources());
    return super.close();
  }
}

/// Applies every event as it arrives.
///
/// Derived states must not go through `Bloc.transformer`: an app-wide
/// `droppable()` or debounce would silently swallow them.
Stream<E> _applyEveryEvent<E>(Stream<E> events, EventMapper<E> mapper) =>
    Stream.multi((controller) {
      final subscription = events.listen(
        (event) => mapper(event).listen(null),
        onDone: controller.close,
      );
      controller.onCancel = subscription.cancel;
    });
