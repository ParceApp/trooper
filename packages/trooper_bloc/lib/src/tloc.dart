import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meta/meta.dart';
import 'package:trooper_bloc/src/events.dart';
import 'package:trooper_bloc/src/sources/trooper_sources.dart';

/// A [Bloc] that derives its state from Trooper sources.
///
/// [watch] loads a resource, [sources] lists what the bloc depends on, and
/// [matchSources] turns the loaded data into a state. Requests, caching,
/// refreshing and error handling stay in the troopers.
///
/// ```dart
/// class LectureTloc extends Tloc<LectureEvent, LectureState> {
///   LectureTloc(this.store, this.id) : super(const LectureLoading());
///
///   final LectureController store;
///   final String id;
///
///   late final lecture = watch(store.lectures[id]);
///   late final bookmarks = watch(store.bookmarks);
///
///   @override
///   List<Watched<Object?>> get sources => [lecture, bookmarks];
///
///   @override
///   void handlers() {
///     on<LectureRefreshed>((event, emit) {
///       store.lectures[id].trigger((), forceRefresh: true);
///     });
///   }
///
///   @override
///   MatchResult matchSources(Emit<LectureState> emit) {
///     switch ((lecture.state, bookmarks.state)) {
///       case (DataLoaded(data: final lecture), DataLoaded(data: final ids)):
///         emit(LectureLoaded(lecture, isBookmarked: ids.contains(id)));
///         return .handled;
///       default:
///         return .unhandled; // continues with onAnyError or onAnyLoading
///     }
///   }
///
///   @override
///   void onAnyLoading(Emit<LectureState> emit) => emit(const LectureLoading());
///
///   @override
///   void onAnyError(
///     Object error,
///     StackTrace? stackTrace,
///     Emit<LectureState> emit,
///   ) => emit(LectureFailed(error));
/// }
/// ```
///
/// Use a `Tubit` if the screen needs no events.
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
