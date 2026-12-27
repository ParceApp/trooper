import 'dart:async';
import 'package:trooper/trooper.dart';

/// Callback invoked when a [Watched] source receives a stream event or its configuration changes.
typedef WatchedUpdateCallback = void Function(Watched<dynamic> source);

/// Strongly-typed reactive handle over a watched [Accessor].
///
/// Created by calling `watch(accessor)` or `observe(accessor)` inside a `Tloc` or `Tubit`.
///
/// Exposes synchronous snapshot access via [state] for Dart pattern matching:
/// ```dart
/// late final user = watch(store.users[userId]);
///
/// @override
/// MatchResult matchSources(Emit<ProfileState> emit) {
///   if (user.state case DataLoaded(:final data)) {
///     emit(ProfileLoaded(data));
///     return .handled;
///   }
///   return .unhandled;
/// }
/// ```
abstract interface class Watched<T> {
  /// The current snapshot state of this source.
  ///
  /// **Snapshot-Locking Guarantee:**
  /// During execution of `matchSources`, this getter returns an immutable frozen snapshot
  /// captured at the start of the execution cycle. Even if background network or cache events
  /// arrive while awaiting asynchronous operations, [state] remains completely stable
  /// within that execution context.
  StatefulData<T> get state;

  /// Synchronously returns whether this source currently holds loaded or refreshing data.
  bool get hasData;

  /// Synchronously returns whether this source is actively loading or refreshing.
  bool get isLoading;

  /// Synchronously returns whether this source is in an error state.
  bool get isError;

  /// Synchronously returns the unwrapped data payload if loaded, or `null` otherwise.
  T? get dataOrNull;
}

/// The source states one `matchSources` run sees.
///
/// Runs can overlap: a run that awaits something may still be suspended when
/// newer data starts the next one. Each run therefore gets its own snapshot,
/// found through the [Zone] its code runs in. Code outside of [run], such as
/// event handlers, keeps reading the live state.
final class SourceSnapshot {
  /// Freezes the current state of all [handles].
  SourceSnapshot(Iterable<WatchedHandle<dynamic>> handles)
    : _states = {for (final handle in handles) handle: handle.liveState};

  static final Object _zoneKey = Object();

  /// The snapshot of the surrounding `matchSources` run, if there is one.
  static SourceSnapshot? get current =>
      Zone.current[_zoneKey] as SourceSnapshot?;

  final Map<WatchedHandle<dynamic>, StatefulData<dynamic>> _states;

  /// Runs [body] so that every [Watched.state] it reads comes from here.
  R run<R>(R Function() body) => runZoned(body, zoneValues: {_zoneKey: this});

  /// Unfreezes the states for callbacks that outlive the run.
  void release() => _states.clear();
}

/// Concrete implementation of [Watched] supporting snapshots and lifecycle events.
final class WatchedHandle<T> implements Watched<T> {
  /// Creates a [WatchedHandle] over [accessor], first subscribed with [open].
  WatchedHandle({
    required this.accessor,
    required this._open,
    required this._onUpdate,
  }) : _liveState = accessor.current();

  /// The underlying [Accessor] being watched.
  final Accessor<T, Parameter> accessor;

  final StatefulStream<T> Function() _open;
  final WatchedUpdateCallback _onUpdate;

  StreamSubscription<StatefulData<T>>? _subscription;
  StatefulData<T> _liveState;

  bool _isDisposed = false;
  bool _isPaused = false;

  /// The latest state of the underlying accessor, or the state at the time of
  /// [pause] while paused.
  StatefulData<T> get liveState => _liveState;

  @override
  StatefulData<T> get state =>
      SourceSnapshot.current?._states[this] as StatefulData<T>? ?? _liveState;

  @override
  bool get hasData => state.isLoaded;

  @override
  bool get isLoading => state.isLoading;

  @override
  bool get isError => state.isError;

  @override
  T? get dataOrNull => state.dataOrNull;

  /// Begins listening to the underlying [Accessor].
  void attach() {
    if (_isDisposed || _subscription != null) return;
    final stream = _open();
    _liveState = accessor.current();
    _subscription = stream.listen(
      _update,
      onError: (Object error, StackTrace stackTrace) => _update(
        DataError<T>(
          error,
          stackTrace: stackTrace,
          staleData: _liveState.dataOrNull,
        ),
      ),
    );
  }

  void _update(StatefulData<T> state) {
    // Updates during a pause are dropped instead of buffered: resume() reads
    // the current state, and replaying outdated ones would make the UI jump.
    if (_isDisposed || _isPaused) return;
    if (state == _liveState) return; // for example the replay on listening
    _liveState = state;
    _onUpdate(this);
  }

  /// Pauses event propagation from this handle.
  void pause() => _isPaused = true;

  /// Resumes event propagation and synchronizes state.
  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _update(accessor.current());
  }

  /// Cancels the stream subscription and marks this handle as disposed.
  void dispose() {
    _isDisposed = true;
    // Not awaited: the listener is gone as soon as cancel() was called, and
    // waiting for the future never ends in the fake time of `testWidgets`.
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
