import 'dart:async';

import 'package:trooper/trooper.dart';

/// The data of a source that a widget no longer watches but still shows.
///
/// Keeps an eye on that source: data that is cleared or whose controller is
/// disposed, for example on logout, must leave the screen.
final class PreviousData<T> {
  /// Calls [onGone] at most once, and never while Flutter builds.
  PreviousData(
    this.data,
    Accessor<T, ()> source, {
    required void Function() onGone,
  }) {
    void gone() {
      _subscription?.cancel().ignore();
      _subscription = null;
      scheduleMicrotask(() {
        if (!_isDisposed) onGone();
      });
    }

    _subscription = source.stream.listen(
      (state) {
        if (state is DataInitial) gone();
      },
      // A selector may fail on data that nobody sees.
      onError: (Object _) {},
      onDone: gone,
    );
  }

  /// What the widget showed last.
  final T data;

  StreamSubscription<void>? _subscription;
  bool _isDisposed = false;

  /// Stops watching the source.
  void dispose() {
    _isDisposed = true;
    _subscription?.cancel().ignore();
  }
}
