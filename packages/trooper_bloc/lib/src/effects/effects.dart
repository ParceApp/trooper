import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meta/meta.dart';
import 'package:trooper_bloc/src/sources/watched.dart';

/// Mixin adding one-off presentation effect capabilities (snackbars, dialogs, navigation)
/// to a `Tloc`, `Tubit` or any other BLoC or Cubit.
///
/// Eliminates the need for external presentation packages or boilerplate `NoActions` types.
///
/// ### Example:
/// ```dart
/// sealed class ProfileEffect {
///   const ProfileEffect();
/// }
///
/// class ShowToastEffect extends ProfileEffect {
///   const ShowToastEffect(this.message);
///   final String message;
/// }
///
/// class ProfileTloc extends Tloc<ProfileEvent, ProfileState> with Effects<ProfileEffect> {
///   ...
///   void onUserSave() {
///     emitEffect(const ShowToastEffect('Profile updated!'));
///   }
/// }
/// ```
///
/// Closing the host also ends [effects].
mixin Effects<F> on Closable {
  late final StreamController<F> _effectsController =
      StreamController<F>.broadcast();

  /// Reactive stream of one-off presentation effects.
  ///
  /// This is a broadcast stream: an effect emitted while nobody listens is
  /// dropped, so a snackbar never shows up late on another screen.
  Stream<F> get effects => _effectsController.stream;

  /// Emits a one-off presentation [effect] to active listeners.
  ///
  /// Ignored once the host component is closed, and in a run of `matchSources`
  /// that newer data has already replaced.
  @protected
  void emitEffect(F effect) {
    if (isClosed || SourceSnapshot.of(this)?.isCurrent() == false) return;
    _effectsController.add(effect);
  }

  /// Closes the host and ends the [effects] stream.
  @override
  @mustCallSuper
  Future<void> close() async {
    // Not awaited: a paused listener would otherwise block closing.
    unawaited(_effectsController.close());
    await super.close();
  }
}
