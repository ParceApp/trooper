import 'dart:async';
import 'package:trooper/types/parameter.dart';

/// Side-effect callbacks for single Trooper queries and local state.
///
/// Encapsulates lifecycle hooks for reacting to data arrivals, errors,
/// and request lifecycles without coupling side effects to presentation UI.
///
/// ### Example:
/// ```dart
/// final userQuery = QueryTrooper<User, ({int id})>(
///   namespace: 'user',
///   fetch: (param) => api.getUser(param.id),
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
}
