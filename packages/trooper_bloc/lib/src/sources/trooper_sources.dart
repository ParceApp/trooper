import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_bloc/src/match_result.dart';
import 'package:trooper_bloc/src/sources/watched.dart';

/// Mixin orchestrating reactive Trooper sources, snapshot-locking, microtask batching,
/// and fallback error/loading cascades.
///
/// Shared between `Tloc` (BLoC) and `Tubit` (Cubit).
mixin TrooperSources<S> {
  final List<WatchedHandle<dynamic, Parameter>> _managedHandles = [];
  bool _isDeriveScheduled = false;
  int _generation = 0;
  bool _initialized = false;
  bool _isPaused = false;

  /// The list of watched source handles whose state changes trigger [matchSources].
  ///
  /// Declare each source as a `late final` field and list it here:
  /// ```dart
  /// late final user = watch(store.users[id]);
  /// late final settings = watch(store.settings);
  ///
  /// @override
  /// List<Watched<Object?>> get sources => [user, settings];
  /// ```
  List<Watched<Object?>> get sources;

  /// Evaluates current source snapshots and performs state transitions.
  ///
  /// Return `MatchResult.handled` (or `.handled`) if a state was emitted.
  /// Return `MatchResult.unhandled` (or `.unhandled`) to delegate to the fallback cascade:
  /// - If any source is in [DataError], [onAnyError] is invoked.
  /// - If any source is in [DataLoading] or [DataInitial], [onAnyLoading] is invoked.
  ///
  /// **Snapshot-Locking Guarantee:**
  /// During execution of [matchSources], every `handle.state` returns an immutable frozen
  /// snapshot taken at the start of the evaluation cycle. Asynchronous operations (`await`)
  /// will never see mutated source states within the same run.
  ///
  /// If newer data arrives while awaiting asynchronous operations, the outdated run is
  /// automatically aborted (restartable concurrency) and a fresh cycle is scheduled.
  FutureOr<MatchResult> matchSources(Emit<S> emit);

  /// Fallback handler invoked when [matchSources] returns [MatchResult.unhandled]
  /// and at least one watched source has not loaded data yet.
  void onAnyLoading(Emit<S> emit);

  /// Fallback handler invoked when [matchSources] returns [MatchResult.unhandled]
  /// and at least one watched source is in a [DataError] state, or [matchSources] throws.
  void onAnyError(Object error, StackTrace? stackTrace, Emit<S> emit);

  /// Watches an [Accessor].
  ///
  /// If [initialParameter] is omitted or `null`:
  /// - If `P` is `()`, defaults to `()`.
  /// - Otherwise, passively listens to the underlying resource stream without triggering an initial fetch.
  ///
  /// Set [eager] to `true` to immediately trigger a fetch with [initialParameter] upon watching.
  /// Any background fetch, refresh, or trigger on the accessor (regardless of parameter)
  /// will emit on this stream and trigger [matchSources].
  Watched<T> watch<T, P extends Parameter>(
    Accessor<T, P> accessor, {
    P? initialParameter,
    bool eager = false,
  }) {
    final effectiveParam =
        initialParameter ?? (const () is P ? const () as P : null);
    final handle = WatchedHandle<T, P>(
      accessor: accessor,
      initialParameter: effectiveParam,
      eager: eager,
      onUpdate: _onSourceUpdate,
    );
    if (isClosed) return handle;
    _managedHandles.add(handle);
    if (_isPaused) handle.pause();
    if (_initialized) handle.attach();
    return handle;
  }

  /// Initializes all declared [sources] and evaluates initial state.
  ///
  /// Automatically invoked during construction of `Tloc` and `Tubit`.
  @protected
  void initializeSources() {
    if (_initialized) return;
    _initialized = true;

    // Reading the getter creates the handles of all `late final` fields.
    sources;

    for (final handle in _managedHandles) {
      handle.attach();
    }

    _scheduleSourceUpdate();
  }

  void _onSourceUpdate(Watched<dynamic> source) {
    _scheduleSourceUpdate();
  }

  /// Schedules source evaluation in the next microtask.
  ///
  /// Multiple synchronous updates from different sources within the same
  /// event-loop turn are coalesced into a single evaluation cycle.
  void _scheduleSourceUpdate() {
    if (isClosed || _isDeriveScheduled) return;
    _isDeriveScheduled = true;
    scheduleMicrotask(_processScheduledSourceUpdate);
  }

  void _processScheduledSourceUpdate() {
    if (isClosed) return;
    _isDeriveScheduled = false;
    triggerSourceEvaluation();
  }

  /// Subclass hook called when a debounced source evaluation should be executed.
  ///
  /// `Tloc` dispatches an internal BLoC event, while `Tubit` executes immediately.
  @protected
  void triggerSourceEvaluation();

  /// Executes source evaluation with snapshot locking and generation tracking.
  @protected
  Future<void> executeSourceEvaluation(
    void Function(S state) emitTarget,
  ) async {
    if (isClosed) return;
    final currentGen = ++_generation;
    bool isCurrent() => currentGen == _generation && !isClosed;

    void guardedEmit(S state) {
      if (isCurrent()) emitTarget(state);
    }

    final snapshot = SourceSnapshot(_managedHandles);
    await snapshot.run(() async {
      try {
        final outcome = matchSources(guardedEmit);
        final result = outcome is Future<MatchResult> ? await outcome : outcome;
        if (isCurrent() && result.isUnhandled) _runFallback(guardedEmit);
      } catch (error, stackTrace) {
        try {
          onSourceException(error, stackTrace);
        } finally {
          if (isCurrent()) _notifyError(error, stackTrace, guardedEmit);
        }
      } finally {
        snapshot.release();
      }
    });
  }

  void _runFallback(Emit<S> emit) {
    // Handles that are missing in [sources] still count, otherwise forgetting
    // one would leave the UI without a loading or error state.
    for (final handle in _managedHandles) {
      if (handle.state case DataError(:final error, :final stackTrace)) {
        _notifyError(error, stackTrace, emit);
        return;
      }
    }
    for (final handle in _managedHandles) {
      if (handle.state is DataLoading || handle.state is DataInitial) {
        onAnyLoading(emit);
        return;
      }
    }
  }

  /// Calls [onAnyError]. If that fails too, the failure is only reported:
  /// there is no further fallback.
  void _notifyError(Object error, StackTrace? stackTrace, Emit<S> emit) {
    try {
      onAnyError(error, stackTrace, emit);
    } catch (error, stackTrace) {
      onSourceException(error, stackTrace);
    }
  }

  /// Manually forces a new execution of [matchSources].
  void rederive() {
    _scheduleSourceUpdate();
  }

  /// Pauses all watched sources.
  @protected
  void pauseSources() {
    _isPaused = true;
    for (final handle in _managedHandles) {
      handle.pause();
    }
  }

  /// Resumes all watched sources and checks for updates.
  @protected
  void resumeSources() {
    _isPaused = false;
    for (final handle in _managedHandles) {
      handle.resume();
    }
    _scheduleSourceUpdate();
  }

  /// Cancels all stream subscriptions for watched sources.
  @protected
  Future<void> disposeSources() async {
    _isDeriveScheduled = false;
    _generation++;
    for (final handle in _managedHandles) {
      handle.dispose();
    }
    _managedHandles.clear();
  }

  /// Subclass hook checking whether the component is closed.
  bool get isClosed;

  /// Subclass hook invoked when an unhandled exception occurs.
  @protected
  void onSourceException(Object error, StackTrace stackTrace);
}
