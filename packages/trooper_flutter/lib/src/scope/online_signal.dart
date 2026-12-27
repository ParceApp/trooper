import 'dart:async';

import 'package:flutter/foundation.dart';

/// Notifies when the device comes back online.
///
/// Listens once to the stream the app supplies, so nested scopes can share a
/// single-subscription stream.
final class OnlineSignal extends ChangeNotifier {
  OnlineSignal(Stream<bool> online) {
    _subscription = online.listen(
      (isOnline) {
        if (isOnline == _isOnline) return;
        _isOnline = isOnline;
        notifyListeners();
      },
      onError: (Object error, StackTrace stackTrace) =>
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'trooper_flutter',
              context: ErrorDescription(
                'while listening to TrooperScope.online',
              ),
            ),
          ),
    );
  }

  late final StreamSubscription<bool> _subscription;

  // Assumed until told otherwise, so a first `true` is not a reconnect.
  bool _isOnline = true;

  /// The last known connection state.
  bool get isOnline => _isOnline;

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
