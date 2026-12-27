import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';

/// The one subscription that all mounted widgets of the same source share.
///
/// It loads the source, and it remembers the last data: a reload or a failure
/// never takes away what is on the screen, even without a cache.
final class SourceSlot<T> {
  SourceSlot._(this._source);

  /// Returns the slot of [source], which exists while a widget uses it.
  static SourceSlot<T> of<T>(Accessor<T, ()> source) =>
      _mounted.putIfAbsent((T, source), () => SourceSlot<T>._(source))
          as SourceSlot<T>;

  static final Map<(Type, Accessor<Object?, ()>), SourceSlot<Object?>>
  _mounted = {};

  final Accessor<T, ()> _source;
  final List<VoidCallback> _listeners = [];
  StreamSubscription<void>? _subscription;
  (T,)? _value;
  bool _isClosed = false;
  bool _mayLoadAgain = true;

  /// Calls [listener] on every change until [detach], and loads the source if
  /// it is missing or stale.
  void attach(VoidCallback listener) {
    // A failure that others already show waits for a retry. Otherwise an error
    // view that contains another widget of the same source would load forever.
    final isShownFailure = _listeners.isNotEmpty && _source.current().isError;
    final StatefulStream<T> stream;
    try {
      stream = _source.watch(initialParameter: (), eager: !isShownFailure);
    } catch (_) {
      _release();
      rethrow;
    }
    // Without a cache, the core does not consider a failure as stale.
    if (_listeners.isEmpty && _source.current().isError) _source.trigger(());
    _listeners.add(listener);
    _subscription ??= stream.listen(
      (_) => _onChange(),
      onDone: () => _isClosed = true,
    );
    if (kDebugMode) _debugCheckParameters();
  }

  /// Ends what [attach] started for [listener].
  void detach(VoidCallback listener) {
    _listeners.remove(listener);
    _release();
  }

  void _release() {
    if (_listeners.isNotEmpty) return;
    _subscription?.cancel().ignore();
    _mounted.remove((T, _source));
  }

  /// What to show now.
  Snapshot<T> read() {
    final state = _source.current();
    switch (state) {
      case DataInitial():
        // Invalidated or cleared, for example on logout: must not stay visible.
        _value = null;
      case DataLoaded(:final data) || DataError(staleData: final data?):
        _value = (data,);
      case DataLoading() || DataError():
        break;
    }
    final value = _value;
    if (value == null) return Snapshot(state, null);
    return Snapshot(switch (state) {
      DataLoading(:final progress) => DataRefreshing(
        value.$1,
        progress: progress,
      ),
      DataError(:final error, :final stackTrace, staleData: null) => DataError(
        error,
        stackTrace: stackTrace,
        staleData: value.$1,
      ),
      _ => state,
    }, value);
  }

  /// Loads again if the source failed.
  void retry() {
    if (!_isClosed && _source.current().isError) {
      _source.refresh(()).ignore();
    }
  }

  void _onChange() {
    switch (_source.current()) {
      case DataInitial():
        _loadAgain();
      case DataLoaded() || DataError():
        _mayLoadAgain = true;
      case DataLoading():
        break;
    }
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  /// Loads a source that lost its data while it is on the screen.
  ///
  /// Waits for the next frame, because a logout usually clears the data and
  /// removes the widgets in one go. Tries once, so a source that never leaves
  /// [DataInitial] causes no loop.
  void _loadAgain() {
    if (!_mayLoadAgain) return;
    _mayLoadAgain = false;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (_isClosed || _listeners.isEmpty) return;
        _source.watch(initialParameter: (), eager: true);
      })
      ..ensureVisualUpdate();
  }

  /// Reports queries that are shown with two parameters at the same time.
  ///
  /// A query without a key has one state, so one of the widgets shows the data
  /// of the other. Checks after the frame, when all widgets have switched.
  static void _debugCheckParameters() {
    if (_isCheckScheduled) return;
    _isCheckScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _isCheckScheduled = false;
      final sources = <Stream<Object?>, Accessor<Object?, ()>>{};
      for (final SourceSlot(:_source) in _mounted.values) {
        // Used directly, it has no parameter that could differ.
        if (_source is Trooper || _source is LoadMore) continue;
        final stream = _source.stream.rawBroadcastStream;
        if (stream == null) continue;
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
                'Declare it with keyedQuery and show c.items[id] instead of '
                'c.item.at((id: id)).',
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
