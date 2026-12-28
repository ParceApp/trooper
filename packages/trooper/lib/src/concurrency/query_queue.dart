import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/config/query_conflict_policy.dart';
import 'package:trooper/src/config/retry_policy.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';

/// Orchestrates in-flight asynchronous operations per [QueryKey].
///
/// Provides:
/// - **Configurable Conflict Handling**: Supports [QueryConflictPolicy] (`cancel`, `forward`, `parallel`).
/// - **Request Deduplication**: Requests with matching parameters share a single in-flight [Future] by default (`deduplicate: true`).
/// - **Safe Supercession (Forwarding)**: Old requests can be cancelled while awaiting callers are seamlessly forwarded to the new result.
/// - **Scoped Cancellation**: Enables cancelling requests by key, query namespace, or globally.
/// - **Lifecycle Integration**: Implements [LifecycleAware] to abort pending tasks on disposal.
///
/// ### Example:
/// ```dart
/// final queryQueue = TrooperQueryQueue();
///
/// const key = QueryKey('search', (term: 'dart'));
///
/// // Two concurrent calls execute the action only once via deduplication:
/// final f1 = queryQueue.execute(key: key, action: (token) => search('dart', token));
/// final f2 = queryQueue.execute(key: key, action: (token) => search('dart', token));
/// assert(identical(f1, f2));
/// ```
final class TrooperQueryQueue with LifecycleAware {
  /// Running requests by query name and entity key, the newest last.
  final Map<(String, Object?), List<_OngoingRequest<dynamic>>> _ongoing = {};
  bool _isDisposed = false;

  /// Whether this query queue has been disposed.
  bool get isDisposed => _isDisposed;

  /// Returns the number of currently active in-flight requests.
  int get activeCount =>
      _ongoing.values.fold(0, (count, slot) => count + slot.length);

  /// Returns `true` if an operation is currently in-flight for [key].
  bool hasOngoing(QueryKey key) => _findOngoing(key) != null;

  /// Executes an asynchronous [action] for the specified [key] governed by [conflictPolicy] and [deduplicate].
  ///
  /// - When [deduplicate] is `true` (the default) and a request matching [key]'s query name, entity key,
  ///   and parameters is in-flight without [forceRefresh], the existing future is reused without
  ///   starting a new network request.
  /// - Under [QueryConflictPolicy.cancel], an active in-flight request for the same slot is cancelled
  ///   and its caller receives a [TrooperCancelledException].
  /// - Under [QueryConflictPolicy.forward], the active request's cancel token is cancelled, but
  ///   the waiting caller's future is chained to the new request without error.
  /// - Under [QueryConflictPolicy.parallel], both requests run concurrently.
  Future<T> execute<T>({
    required QueryKey key,
    required Future<T> Function(TrooperCancelToken token) action,
    QueryConflictPolicy conflictPolicy = QueryConflictPolicy.forward,
    bool deduplicate = true,
    bool forceRefresh = false,
    Duration? timeout,
    RetryPolicy? retryPolicy,
  }) {
    if (_isDisposed) {
      return Future.error(
        StateError('Cannot execute request on a disposed TrooperQueryQueue'),
      );
    }

    final sameParameter = _findOngoing(key, matchParameter: true);

    // 1. Deduplication: join a request with the same parameter
    if (sameParameter != null && !forceRefresh && deduplicate) {
      sameParameter.isShared = true;
      final running = sameParameter.future;
      if (running is Future<T>) return running;
      return Future.error(
        StateError(
          'Two queries of different types share the name "${key.name}" and a '
          'query queue. Give each a namespace of its own.',
        ),
      );
    }

    // Callers are only forwarded to a request for the data they asked for.
    final existing = conflictPolicy == QueryConflictPolicy.forward
        ? sameParameter
        : _findOngoing(key);

    // Preparing
    final cancelToken = TrooperCancelToken();
    final completer = Completer<T>();
    final ongoing = _OngoingRequest<T>(
      key: key,
      future: completer.future,
      completer: completer,
      cancelToken: cancelToken,
    );

    // 2. Handle active in-flight request based on conflictPolicy
    if (existing != null) {
      switch (conflictPolicy) {
        case QueryConflictPolicy.cancel:
          existing.cancelToken.cancel(
            reason: 'Replaced by newer request for ${key.describe()}',
          );
          if (!existing.completer.isCompleted) {
            existing.completer.completeError(
              TrooperCancelledException(
                message:
                    'The query request was superseded by a newer request for ${key.describe()}.',
              ),
            );
          }
          _remove(existing);

        case QueryConflictPolicy.forward:
          existing.isForwarded = true;
          existing.cancelToken.cancel(
            reason: 'Superseded by newer request for ${key.describe()}',
          );
          _linkCompleter(existing.completer, completer.future);
          _remove(existing);

        case QueryConflictPolicy.parallel:
          // Keep existing running in parallel; do not cancel or remove.
          break;
      }
    }

    _ongoing.putIfAbsent((key.name, key.key), () => []).add(ongoing);

    bool mayComplete() => !ongoing.isForwarded && !completer.isCompleted;

    Future<void> runTask() async {
      try {
        var attempt = 0;
        while (true) {
          attempt++;
          try {
            Future<T> actionFuture = action(cancelToken);
            if (timeout != null) {
              actionFuture = actionFuture.timeout(
                timeout,
                onTimeout: () => throw TrooperTimeoutException(
                  timeout: timeout,
                  message:
                      'Operation on ${key.describe()} timed out after ${timeout.inMilliseconds} ms.',
                ),
              );
            }
            final result = await actionFuture;
            if (mayComplete()) {
              completer.complete(result);
            }
            break;
          } catch (error, stackTrace) {
            final isCancelled =
                cancelToken.isCancelled || error is TrooperCancelledException;
            final shouldRetry =
                !isCancelled &&
                retryPolicy != null &&
                _shouldRetry(retryPolicy, error, attempt);

            if (shouldRetry) {
              final delay = retryPolicy.delayForAttempt(attempt);
              if (delay > Duration.zero) {
                await _backoff(delay, cancelToken);
              }
              if (cancelToken.isCancelled) {
                if (mayComplete()) {
                  completer.completeError(
                    TrooperCancelledException(
                      message: cancelToken.reason ?? 'Operation cancelled',
                    ),
                    stackTrace,
                  );
                }
                break;
              }
              continue;
            }

            if (error is TrooperTimeoutException) {
              // Nobody waits any more, so let the request stop as well.
              cancelToken.cancel(reason: error.message);
            }
            if (mayComplete()) {
              completer.completeError(error, stackTrace);
            }
            break;
          }
        }
      } finally {
        _remove(ongoing);
      }
    }

    runTask().ignore();

    return completer.future;
  }

  /// Cancels any active in-flight request matching the exact [key].
  void cancel(QueryKey key, {String? reason}) => _cancelRequests(
    _ongoing[(key.name, key.key)]?.where(
      (r) => r.key.matchesParameter(key.parameter),
    ),
    reason ?? 'Cancelled for ${key.describe()}',
  );

  /// Cancels all ongoing requests under [namespace].
  void cancelNamespace(String namespace, {String? reason}) => cancelWhere(
    (key) => key.matchesName(namespace),
    reason: reason ?? 'Cancelled query namespace $namespace',
  );

  /// Cancels all ongoing requests of one query name and entity key.
  @internal
  void cancelSlot(String name, Object? entityKey, {required String reason}) =>
      _cancelRequests(_ongoing[(name, entityKey)], reason);

  /// Cancels the request for [key] with [token], unless someone else joined it.
  @internal
  void cancelUnshared(
    QueryKey key,
    TrooperCancelToken token, {
    required String reason,
  }) => _cancelRequests(
    _ongoing[(key.name, key.key)]?.where(
      (r) => identical(r.cancelToken, token) && !r.isShared,
    ),
    reason,
  );

  /// Cancels all ongoing requests whose [QueryKey] satisfies [predicate].
  void cancelWhere(bool Function(QueryKey key) predicate, {String? reason}) =>
      _cancelRequests(
        _ongoing.values.expand((slot) => slot).where((r) => predicate(r.key)),
        reason ?? 'Cancelled by query queue',
      );

  /// Cancels all currently executing requests.
  void cancelAll({String? reason}) => _cancelRequests(
    _ongoing.values.expand((slot) => slot),
    reason ?? 'Cancelled all requests',
  );

  void _cancelRequests(
    Iterable<_OngoingRequest<dynamic>>? requests,
    String reason,
  ) {
    if (_isDisposed || requests == null) return;
    for (final request in requests.toList()) {
      _remove(request);
      request.cancelToken.cancel(reason: reason);
      if (!request.completer.isCompleted) {
        request.completer.completeError(
          TrooperCancelledException(message: reason),
        );
      }
    }
  }

  void _remove(_OngoingRequest<dynamic> request) {
    final slot = (request.key.name, request.key.key);
    final requests = _ongoing[slot]?..remove(request);
    if (requests != null && requests.isEmpty) _ongoing.remove(slot);
  }

  /// Asks [policy], treating a `retryWhen` that throws as "do not retry".
  static bool _shouldRetry(RetryPolicy policy, Object error, int attempt) {
    try {
      return policy.shouldRetry(error, attempt);
    } catch (callbackError, stackTrace) {
      Zone.current.handleUncaughtError(callbackError, stackTrace);
      return false;
    }
  }

  /// Waits for [delay], or until [token] is cancelled.
  static Future<void> _backoff(Duration delay, TrooperCancelToken token) {
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final timer = Timer(delay, finish);
    final removeListener = token.onCancel(() {
      timer.cancel();
      finish();
    });
    return done.future.whenComplete(removeListener);
  }

  /// The newest running request for the slot of [key].
  _OngoingRequest<dynamic>? _findOngoing(
    QueryKey key, {
    bool matchParameter = false,
  }) {
    final requests = _ongoing[(key.name, key.key)];
    if (requests == null || !matchParameter) return requests?.last;
    for (final request in requests.reversed) {
      if (request.key.matchesParameter(key.parameter)) return request;
    }
    return null;
  }

  void _linkCompleter<R>(Completer<dynamic> oldCompleter, Future<R> newFuture) {
    newFuture.then(
      (value) {
        if (!oldCompleter.isCompleted) {
          oldCompleter.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!oldCompleter.isCompleted) {
          oldCompleter.completeError(error, stackTrace);
        }
      },
    );
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    cancelAll(reason: 'TrooperQueryQueue disposed');
    _isDisposed = true;
  }
}

class _OngoingRequest<T> {
  _OngoingRequest({
    required this.key,
    required this.future,
    required this.completer,
    required this.cancelToken,
  });

  final QueryKey key;
  final Future<T> future;
  final Completer<T> completer;
  final TrooperCancelToken cancelToken;

  /// Whether a second caller of the queue waits for this request.
  bool isShared = false;

  /// Set once a newer request took over this caller under
  /// [QueryConflictPolicy.forward].
  bool isForwarded = false;
}
