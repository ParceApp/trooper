import 'dart:async';
import 'package:trooper/types/parameter.dart';

/// Side-effect callbacks for single Trooper queries and local state.
///
/// Encapsulates lifecycle hooks for reacting to data arrivals, errors,
/// and request lifecycles without coupling side effects to presentation UI.
///
/// ### Example:
/// ```dart
/// final profile = QueryTrooper<User, ()>(
///   namespace: 'profile',
///   fetch: (_) => api.getProfile(),
///   sideEffects: TrooperSideEffects(
///     onData: (user, param) => analytics.logUserLoaded(user.id),
///     onError: (error, stack, param) => crashlytics.report(error, stack),
///   ),
/// );
/// ```
///
/// A callback that throws (or returns a failing [Future]) does not affect the
/// request, its result or the other callbacks. The error is reported to the
/// current [Zone] as an uncaught error, so it reaches `runZonedGuarded`,
/// `PlatformDispatcher.onError` or your crash reporter.
final class TrooperSideEffects<T, P extends Parameter> {
  /// Creates a [TrooperSideEffects] bundle.
  const TrooperSideEffects({
    this.onData,
    this.onError,
    this.onRequestStarted,
    this.transformRequestResult,
    this.onExpired,
  });

  /// Invoked when fresh data is loaded, set, or revalidated.
  final FutureOr<void> Function(T data, P param)? onData;

  /// Invoked when an asynchronous operation fails with an error.
  final FutureOr<void> Function(Object error, StackTrace stackTrace, P param)?
  onError;

  /// Invoked when an asynchronous request or fetch begins.
  final FutureOr<void> Function(P param)? onRequestStarted;

  /// Transforms fetched data (or each event of a stream) before it reaches
  /// cache, storage, stream and callers.
  ///
  /// May be asynchronous. If it throws, the request fails with that error.
  final FutureOr<T> Function(T data, P param)? transformRequestResult;

  /// Invoked once when the visible data reaches the end of its
  /// `timeToLive` while someone watches it, for example to show a hint.
  ///
  /// If the app was paused at that moment, it runs on `resume()`. It does not
  /// run for local state, which never expires. To load again, use
  /// `TrooperConfig.refetchBeforeExpiry` instead.
  final FutureOr<void> Function(T data, P param)? onExpired;
}
