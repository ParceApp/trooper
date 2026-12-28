import 'dart:async';

import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';

/// What happens to visible data around the end of its time to live.
abstract interface class ExpiryTarget<T> {
  /// How long before the end the data loads again, or `null` if it does not.
  Duration? get refetchLead;

  /// The visible state.
  StatefulData<T> get state;

  /// Whether someone sees the state now, in an app that is not paused.
  bool get isWatched;

  /// Loads the visible data again.
  void refetch();

  /// The visible [data] has expired.
  void onExpired(T data);

  /// Removes expired data from the screen if it is not wanted there.
  void hideExpired();
}

/// Runs an [ExpiryTarget] on time.
///
/// Each loaded value causes at most one reload before its end and one at its
/// end, so a failing source is not asked again and again. A timer only runs
/// while someone watches.
final class ExpiryTimer<T> {
  /// Creates a timer that starts with the next [update].
  ExpiryTimer(this._target);

  /// Longer timers fire at once on the web.
  static const Duration _maxDelay = Duration(days: 1);

  final ExpiryTarget<T> _target;

  /// Describes the visible value, or `null` if there is none that expires.
  DataMetadata? _metadata;
  bool _isRefetched = false;
  bool _isExpired = false;
  Timer? _timer;

  /// Follows a new state, listener or pause.
  void update() {
    final previous = _metadata;
    _follow(_target.state);
    if (!_target.isWatched) return stop();
    // The timer of a value goes on, whatever else changes.
    if (_timer != null && _metadata == previous) return;

    stop();
    final expiresAt = _metadata?.expiresAt;
    if (expiresAt == null || _isExpired) return;
    final lead = _refetchLead;
    if (lead != null && !_isRefetched) {
      _schedule(expiresAt.subtract(lead), _refetchEarly);
    } else {
      _schedule(expiresAt, _expire);
    }
  }

  /// Does nothing more until the next [update].
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Handles data that expired while the app was paused.
  void catchUp() {
    if (_target.isWatched && !_isExpired && (_metadata?.isStale ?? false)) {
      _expire();
    } else {
      update();
    }
  }

  /// A value from `set()` is not replaced: the server may not know it yet.
  Duration? get _refetchLead =>
      _metadata?.source == DataSource.local ? null : _target.refetchLead;

  void _follow(StatefulData<T> state) {
    switch (state) {
      case DataLoaded<T>(:final metadata) when metadata != _metadata:
        _metadata = metadata;
        _isRefetched = false;
        // Data that was too old from the start does not expire here.
        _isExpired = metadata?.isStale ?? false;
      case DataInitial() || DataLoading() || DataError(staleData: null):
        _metadata = null;
      // The same value is still visible, maybe next to an error.
      case DataLoaded() || DataError():
    }
  }

  void _schedule(DateTime due, void Function() action, {Duration? atMost}) {
    var delay = due.difference(DateTime.now());
    if (atMost != null && atMost < delay) delay = atMost;
    final isTooLong = delay > _maxDelay;
    _timer = Timer(isTooLong ? _maxDelay : delay, () {
      _timer = null;
      isTooLong ? update() : action();
    });
  }

  void _refetchEarly() {
    _isRefetched = true;
    final lead = _refetchLead;
    final expiresAt = _metadata?.expiresAt;
    // With a lead of zero, both moments are the same.
    if (lead == Duration.zero || expiresAt == null) return _expire();
    // Counted from this moment, so that it also works with a fake clock.
    _schedule(expiresAt, _expire, atMost: lead);
    _refetch();
  }

  void _expire() {
    _isExpired = true;
    final state = _target.state;
    if (state is DataLoaded<T>) {
      _target.onExpired(state.data);
    } else if (state case DataError<T>(:final staleData?)) {
      _target.onExpired(staleData);
    }
    if (_refetchLead != null) {
      _refetch();
      _target.hideExpired();
    }
    update();
  }

  /// Loads again, unless that is running already or has just failed.
  void _refetch() {
    final state = _target.state;
    if (state is DataLoaded<T> && state is! DataRefreshing<T>) {
      _target.refetch();
    }
  }
}
