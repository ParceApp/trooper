import 'dart:async';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';

/// A sequential FIFO execution queue for mutations and write operations.
///
/// Ensures that write operations execute strictly in the order they were submitted,
/// preventing race conditions and out-of-order state overwrites.
///
/// ### Example:
/// ```dart
/// final queue = TrooperMutationQueue();
///
/// // These execute strictly sequentially:
/// queue.add(() => updateProfile(name: 'Alice'));
/// queue.add(() => updateProfile(name: 'Bob'));
/// ```
///
/// A task may wait for another task of the same queue, e.g. a checkout that
/// saves the address first: the inner task runs at once, as part of the outer
/// one. Two tasks that wait for each other over two queues still block forever.
final class TrooperMutationQueue with LifecycleAware {
  late final _Lane _lane = _Lane(this);

  /// Whether this queue has been disposed.
  bool get isDisposed => _lane.isClosed;

  /// The number of tasks currently executing or waiting in the queue.
  ///
  /// Tasks inside another task count as part of it.
  int get pendingCount => _lane.pending;

  /// Returns `true` if a mutation is actively running or queued.
  bool get isProcessing => pendingCount > 0;

  /// Enqueues an asynchronous [task] and returns a [Future] completing with its result.
  ///
  /// Tasks execute sequentially. If a prior task throws an error, subsequent tasks
  /// in the queue still execute normally.
  Future<T> add<T>(Future<T> Function() task) {
    // Set while a task of this queue runs; closed once that task is done.
    final inner = Zone.current[this];
    final lane = inner is _Lane && (isDisposed || !inner.isClosed)
        ? inner
        : _lane;
    return lane.add(task);
  }

  @override
  Future<void> dispose() async => _lane.close();
}

/// Runs tasks one after another. Every running task has a lane of its own for
/// the tasks it adds.
final class _Lane {
  _Lane(this._queue);

  final TrooperMutationQueue _queue;
  final Set<Completer<dynamic>> _waiting = {};
  Future<void> _tail = Future.value();
  _Lane? _inner;
  int pending = 0;
  bool isClosed = false;

  Future<T> add<T>(Future<T> Function() task) {
    if (isClosed) {
      return Future.error(
        StateError('Cannot enqueue task to a disposed TrooperMutationQueue'),
      );
    }
    pending++;
    final result = Completer<T>();
    _waiting.add(result);
    _tail = _tail.then((_) async {
      // Otherwise it was cancelled by close().
      if (_waiting.remove(result)) await _run(task, result);
    });
    return result.future;
  }

  Future<void> _run<T>(Future<T> Function() task, Completer<T> result) async {
    final inner = _inner = _Lane(_queue);
    try {
      result.complete(await runZoned(task, zoneValues: {_queue: inner}));
    } catch (error, stackTrace) {
      result.completeError(error, stackTrace);
    }
    // Tasks that were added but not awaited belong to this one, too.
    while (inner.pending > 0) {
      await inner._tail;
    }
    inner.isClosed = true;
    _inner = null;
    pending--;
  }

  /// Cancels all tasks that did not start yet.
  void close() {
    isClosed = true;
    _inner?.close();
    for (final result in _waiting) {
      pending--;
      result.completeError(
        const TrooperCancelledException(message: 'MutationQueue was disposed'),
      );
    }
    _waiting.clear();
  }
}
