import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meta/meta.dart';
import 'package:trooper_bloc/src/sources/trooper_sources.dart';

/// A [Cubit] that derives its state from Trooper sources.
///
/// Like a `Tloc`, but called through methods instead of events:
/// ```dart
/// class ProfileTubit extends Tubit<ProfileState> {
///   ProfileTubit(this.store, this.userId) : super(const ProfileLoading());
///
///   final ProfileController store;
///   final String userId;
///
///   late final user = watch(store.users[userId]);
///
///   @override
///   List<Watched<Object?>> get sources => [user];
///
///   void refresh() => store.users[userId].trigger((), forceRefresh: true);
///
///   @override
///   MatchResult matchSources(Emit<ProfileState> emit) {
///     if (user.state case DataLoaded(:final data)) {
///       emit(ProfileLoaded(data));
///       return .handled;
///     }
///     return .unhandled; // continues with onAnyError or onAnyLoading
///   }
///
///   @override
///   void onAnyLoading(Emit<ProfileState> emit) => emit(const ProfileLoading());
///
///   @override
///   void onAnyError(
///     Object error,
///     StackTrace? stackTrace,
///     Emit<ProfileState> emit,
///   ) => emit(ProfileFailed(error));
/// }
/// ```
///
/// ### Extending
/// Extend this class; do not `implements` it. Implementing it is not
/// supported, and new members can be added in minor releases.
abstract class Tubit<State> extends Cubit<State> with TrooperSources<State> {
  /// Creates a [Tubit] initialized with [initialState].
  Tubit(super.initialState) {
    initializeSources();
  }

  /// Updates the state of the [Tubit].
  ///
  /// Ignored once the [Tubit] is closed, so a method that is still awaiting a
  /// request when its screen disappears does not crash.
  @override
  void emit(State state) {
    if (isClosed) return;
    super.emit(state);
  }

  @override
  void triggerSourceEvaluation() {
    if (!isClosed) {
      // Unlike Cubit, also skip the first state if it equals the initial one,
      // so that a cold start does not report loading twice.
      executeSourceEvaluation((next) {
        if (next != state) emit(next);
      });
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
