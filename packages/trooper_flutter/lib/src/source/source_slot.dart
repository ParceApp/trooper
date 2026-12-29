import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';

/// The one subscription that all mounted widgets of the same source share.
final class SourceSlot<T> {
  SourceSlot._(this._source);

  /// Returns the slot of [source], which exists while a widget uses it.
  static SourceSlot<T> of<T>(Accessor<T, ()> source) =>
      _mounted.putIfAbsent((T, source), () => SourceSlot<T>._(source))
          as SourceSlot<T>;

  static final Map<(Type, Accessor<Object?, ()>), SourceSlot<Object?>>
  _mounted = {};

  /// How often a source may lose its data in a row before a reload finished.
  ///
  /// Without a limit, a source that cancels each of its loads would be asked
  /// again in every frame.
  static const int _maxReloads = 3;

  final Accessor<T, ()> _source;
  final List<VoidCallback> _listeners = [];
  StreamSubscription<void>? _subscription;
  int _reloads = 0;

  /// What to show now.
  ///
  /// Follows the events of the source instead of reading its current state, so
  /// data that was cleared and loads again is not mistaken for a refresh.
  Snapshot<T> get snapshot => _snapshot;
  late Snapshot<T> _snapshot;

  /// Calls [listener] on every change until [detach], and loads the source if
  /// it is missing or stale.
  void attach(VoidCallback listener) {
    final StatefulStream<T> stream;
    try {
      stream = _source.watch(initialParameter: (), eager: true);
    } catch (_) {
      _releaseIfUnused();
      rethrow;
    }
    _listeners.add(listener);
    if (_subscription == null) {
      _snapshot = Snapshot.after(null, _source.current());
      _subscription = stream.listen(_onState);
    }
    if (kDebugMode) _debugCheckParameters();
  }

  /// Ends what [attach] started for [listener].
  ///
  /// The subscription stays until the end of the frame. When a row is inserted
  /// into a list, every row below it moves to another widget, and that must
  /// neither load again nor reconnect.
  void detach(VoidCallback listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) _afterFrame(_releaseIfUnused);
  }

  void _releaseIfUnused() {
    if (_listeners.isNotEmpty || _mounted[(T, _source)] != this) return;
    _mounted.remove((T, _source));
    _subscription?.cancel().ignore();
  }

  /// Loads again if the source failed.
  void retry() {
    if (_source.current().isError) _source.refresh(()).ignore();
  }

  void _onState(StatefulData<T> state) {
    final wasEmpty = _snapshot.state is DataInitial;
    _snapshot = Snapshot.after(_snapshot, state);
    switch (state) {
      case DataInitial() when !wasEmpty:
        _loadAgain();
      case DataLoaded() || DataError():
        _reloads = 0;
      case DataInitial() || DataLoading():
        break;
    }
    for (final listener in List.of(_listeners)) {
      try {
        listener();
      } catch (error, stackTrace) {
        // The other widgets must not miss the change.
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'trooper_flutter',
            context: ErrorDescription(
              'while a selector or a callback handled a change of a source',
            ),
          ),
        );
      }
    }
  }

  /// Loads a source that lost its data while it is on the screen.
  ///
  /// Waits for the next frame, because a logout usually clears the data and
  /// removes the widgets in one go.
  void _loadAgain() {
    if (_reloads == _maxReloads) return;
    _reloads++;
    _afterFrame(() {
      if (_listeners.isEmpty || _snapshot.state is! DataInitial) return;
      try {
        _source.watch(initialParameter: (), eager: true);
      } on StateError {
        // Disposed in this frame. The widgets are about to leave as well.
      }
    });
  }

  static void _afterFrame(VoidCallback callback) => SchedulerBinding.instance
    ..addPostFrameCallback((_) => callback())
    ..ensureVisualUpdate();

  /// Reports queries that are shown with two parameters at the same time.
  ///
  /// A query without a key has one state, so one of the widgets shows the data
  /// of the other. Checks after the frame, when all widgets have switched.
  static void _debugCheckParameters() {
    if (_isCheckScheduled) return;
    _isCheckScheduled = true;
    _afterFrame(() {
      _isCheckScheduled = false;
      final sources = <Stream<Object?>, Accessor<Object?, ()>>{};
      for (final SourceSlot(:_source, :_listeners) in _mounted.values) {
        final stream = _source.stream.rawBroadcastStream;
        // A trooper that is shown directly has no parameter to mix up.
        if (_listeners.isEmpty || stream == null || _source is Trooper) {
          continue;
        }
        final other = sources[stream] ??= _source;
        if (other == _source) continue;
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: FlutterError.fromParts([
              ErrorSummary(
                'One query is shown with two parameters at the same time.',
              ),
              ErrorDescription(
                'A query without a key has one state. Two widgets asked for '
                'different parameters, so both show the data that was loaded '
                'last.',
              ),
              ErrorHint(
                'What is on the screen at the same time needs a key: declare '
                'it with keyedQuery and show c.items[id] instead of '
                'c.item.withParams((id: id)).',
              ),
            ]),
            library: 'trooper_flutter',
          ),
        );
        return;
      }
    });
  }

  static bool _isCheckScheduled = false;
}
