import 'dart:async';
import 'package:trooper/types/parameter.dart';

/// Side-effect callbacks for keyed KeyedQueryTrooper collections.
///
/// Each callback receives the specific entity key along with the payload and parameters.
///
/// ### Example:
/// ```dart
/// final lectureQuery = KeyedQueryTrooper<String, Lecture, ()>(
///   namespace: 'lecture',
///   fetch: (id, _) => api.getLecture(id),
///   sideEffects: KeyedTrooperSideEffects(
///     onData: (id, lecture, _) => print('Lecture $id loaded: ${lecture.title}'),
///     onError: (id, error, _, __) => print('Failed to load lecture $id: $error'),
///   ),
/// );
/// ```
///
/// A callback that throws (or returns a failing [Future]) does not affect the
/// request, its result or the other callbacks. The error is reported to the
/// current [Zone] as an uncaught error, so it reaches `runZonedGuarded`,
/// `PlatformDispatcher.onError` or your crash reporter.
final class KeyedTrooperSideEffects<K, T, P extends Parameter> {
  /// Creates a [KeyedTrooperSideEffects] bundle.
  const KeyedTrooperSideEffects({
    this.onData,
    this.onError,
    this.onRequestStarted,
    this.transformRequestResult,
  });

  /// Invoked when fresh data is loaded, set, or revalidated for the entity key.
  final FutureOr<void> Function(K key, T data, P param)? onData;

  /// Invoked when an asynchronous operation for the entity key fails with an error.
  final FutureOr<void> Function(
    K key,
    Object error,
    StackTrace stackTrace,
    P param,
  )?
  onError;

  /// Invoked when an asynchronous request for the entity key begins.
  final FutureOr<void> Function(K key, P param)? onRequestStarted;

  /// Transforms fetched data (or each event of a stream) of the entity key
  /// before it reaches cache, storage, stream and callers.
  ///
  /// May be asynchronous. If it throws, the request fails with that error.
  final FutureOr<T> Function(K key, T data, P param)? transformRequestResult;
}
