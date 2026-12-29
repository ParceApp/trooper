import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:trooper/trooper.dart';

/// Notifies when the device comes back online.
///
/// Scopes that get the same stream share one signal, so a stream that allows a
/// single listener works for all of them.
final class OnlineSignal extends ChangeNotifier {
  OnlineSignal._(this._stream) {
    try {
      _subscription = _stream.listen(_onChange, onError: _report);
    } catch (error, stackTrace) {
      // For example a stream that had its only listener before. The app works
      // without this signal, so it must not fail because of it.
      _report(error, stackTrace);
    }
  }

  /// Returns the signal of [stream]. Call [release] when you are done.
  factory OnlineSignal.of(Stream<bool> stream) =>
      (_signals[stream] ??= OnlineSignal._(stream)).._users += 1;

  static final Map<Stream<bool>, OnlineSignal> _signals = {};

  final Stream<bool> _stream;
  StreamSubscription<bool>? _subscription;
  final Set<TrooperController> _recovered = Set.identity();
  int _users = 0;

  // Assumed until told otherwise, so a first `true` is not a reconnect.
  bool _isOnline = true;

  void _onChange(bool isOnline) {
    if (isOnline == _isOnline) return;
    _isOnline = isOnline;
    if (!isOnline) return;
    _recovered.clear();
    notifyListeners();
  }

  static void _report(Object error, StackTrace stackTrace) =>
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'trooper_flutter',
          context: ErrorDescription('while listening to TrooperScope.online'),
        ),
      );

  /// Whether the caller has to recover [controller] after this reconnect.
  ///
  /// Only the first caller has to: several scopes can provide one controller.
  bool claimRecovery(TrooperController controller) =>
      _recovered.add(controller);

  /// Ends what [OnlineSignal.of] started.
  void release() {
    if (--_users > 0) return;
    _signals.remove(_stream);
    _subscription?.cancel().ignore();
    dispose();
  }
}
