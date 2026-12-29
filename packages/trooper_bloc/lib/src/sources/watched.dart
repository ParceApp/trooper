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
/// event handlers, reads the live state.
final class SourceSnapshot {
  /// Freezes the current state of all [handles] for a run of [owner].
  ///
  /// [isCurrent] tells whether the run has not been replaced by a newer one.
  SourceSnapshot(
    Iterable<WatchedHandle<dynamic>> handles, {
    required this.owner,
    required this.isCurrent,
  }) : _states = {for (final handle in handles) handle: handle._freeze()};

  static final Object _zoneKey = Object();

  /// The snapshot of the surrounding `matchSources` run, if [owner] runs it.
  ///
  /// Such a run can also call other blocs. Its snapshot must not affect them.
  static SourceSnapshot? of(Object owner) {
    final snapshot = Zone.current[_zoneKey] as SourceSnapshot?;
    return snapshot != null &&
            !snapshot._isReleased &&
            identical(snapshot.owner, owner)
        ? snapshot
        : null;
  }

  /// The bloc or cubit whose `matchSources` runs.
  final Object owner;

  /// Whether the run has not been replaced by a newer one.
  final bool Function() isCurrent;

  final Map<WatchedHandle<dynamic>, StatefulData<dynamic>> _states;

  /// The zone [run] was called in, without the zones of other snapshots. A
  /// run started from within a run would otherwise keep all of them alive.
  final Zone _outerZone =
      (Zone.current[_zoneKey] as SourceSnapshot?)?._outerZone ?? Zone.current;

  bool _isReleased = false;

  /// Runs [body] so that every [Watched.state] it reads comes from here.
  R run<R>(R Function() body) =>
      _outerZone.fork(zoneValues: {_zoneKey: this}).run(body);

  /// Unfreezes the states for callbacks that outlive the run.
  void release() {
    _isReleased = true;
    _states.clear();
  }

  // A source that is used for the first time during the run is frozen then.
  StatefulData<dynamic> _stateOf(WatchedHandle<dynamic> handle) =>
      _states.putIfAbsent(handle, () => handle.liveState);
}

/// Concrete implementation of [Watched] supporting snapshots and lifecycle events.
final class WatchedHandle<T> implements Watched<T> {
  /// Creates a [WatchedHandle] over [accessor], subscribed with [open].
  WatchedHandle({
    required this.owner,
    required this.accessor,
    required this._open,
    required this._onUpdate,
  });

  /// The bloc or cubit that watches [accessor].
  final Object owner;

  /// The underlying [Accessor] being watched.
  final Accessor<T, Parameter> accessor;

  final StatefulStream<T> Function() _open;
  final WatchedUpdateCallback _onUpdate;

  StreamSubscription<StatefulData<T>>? _subscription;

  /// What the last derivation used or was told about.
  StatefulData<T>? _knownState;

  /// The state shown during a pause.
  StatefulData<T>? _pausedState;

  /// An error of the stream itself, which the accessor does not know about,
  /// and the state of the accessor at that time. Applies until that changes or
  /// the next event arrives.
  ({DataError<T> error, StatefulData<T> during})? _streamError;

  bool _isDisposed = false;

  /// The latest state of the underlying accessor, or the state at the time of
  /// [pause] while paused.
  ///
  /// Read from the accessor instead of remembered from the stream, whose
  /// events arrive later: code that just changed the data sees the change, and
  /// all sources show the same moment.
  StatefulData<T> get liveState {
    if (_pausedState case final paused?) return paused;
    final state = accessor.current();
    return switch (_streamError) {
      (:final error, :final during) when during == state => error,
      _ => state,
    };
  }

  @override
  StatefulData<T> get state {
    final snapshot = SourceSnapshot.of(owner);
    if (snapshot == null) return liveState;
    return snapshot._stateOf(this) as StatefulData<T>;
  }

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
    _knownState = liveState;
    _subscription = stream.listen(
      (_) {
        _streamError = null;
        _onEvent();
      },
      onError: (Object error, StackTrace stackTrace) {
        _streamError = (
          error: DataError<T>(
            error,
            stackTrace: stackTrace,
            staleData: accessor.currentData(),
          ),
          during: accessor.current(),
        );
        _onEvent();
      },
    );
  }

  void _onEvent() {
    if (_isDisposed || _pausedState != null) return;
    // Several changes in a row arrive as one event each, but the first one
    // already leads to a derivation with the latest state.
    final state = liveState;
    if (state == _knownState) return;
    _knownState = state;
    _onUpdate(this);
  }

  StatefulData<T> _freeze() => _knownState = liveState;

  /// Keeps showing the current state and reports no updates.
  void pause() => _pausedState ??= liveState;

  /// Continues with the current state of the accessor.
  void resume() {
    if (_pausedState == null) return;
    _pausedState = null;
    _onEvent();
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
