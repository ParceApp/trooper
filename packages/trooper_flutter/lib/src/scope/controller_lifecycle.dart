import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/scope/online_signal.dart';

/// Drives one controller from the app lifecycle and the online signal.
///
/// Pausing and resuming never overlap: a change that arrives while the other
/// one is still running is applied afterwards, and changes that cancel each
/// other out are skipped.
final class ControllerLifecycle {
  ControllerLifecycle(
    this._controller, {
    required this.pauseAfter,
    @visibleForTesting this._now = DateTime.now,
  }) {
    _app = AppLifecycleListener(
      onHide: _onHide,
      onShow: _onShow,
      // An Android activity that is opened again skips `onShow`.
      onResume: _onShow,
    );
  }

  final TrooperController _controller;
  final DateTime Function() _now;

  /// How long the app must be hidden before the controller pauses, or `null`
  /// to never pause it.
  Duration? pauseAfter;

  /// Tells when the device is online again.
  OnlineSignal? get online => _online;
  OnlineSignal? _online;
  set online(OnlineSignal? value) {
    if (value == _online) return;
    _online?.removeListener(_onOnline);
    _online = value?..addListener(_onOnline);
  }

  late final AppLifecycleListener _app;
  Timer? _grace;
  DateTime? _hiddenAt;

  bool _wantsPause = false;
  bool _wantsRecovery = false;
  bool _isPaused = false;
  bool _isRunning = false;
  bool _isDisposed = false;

  void _onHide() {
    _hiddenAt = _now();
    _grace?.cancel();
    if (pauseAfter case final delay?) {
      _grace = Timer(delay, () => _setPaused(true));
    }
  }

  void _onShow() {
    _grace?.cancel();
    final hiddenAt = _hiddenAt;
    _hiddenAt = null;
    // iOS suspends the app without letting the timer fire. Sockets are dead
    // by then, so catch up on the pause before resuming.
    if (!_wantsPause &&
        hiddenAt != null &&
        pauseAfter != null &&
        _now().difference(hiddenAt) >= pauseAfter!) {
      _setPaused(true);
    }
    _setPaused(false);
  }

  void _onOnline() {
    if (!_online!.claimRecovery(_controller)) return;
    _wantsRecovery = true;
    unawaited(_run());
  }

  void _setPaused(bool value) {
    if (_wantsPause == value) return;
    _wantsPause = value;
    unawaited(_run());
  }

  Future<void> _run() async {
    if (_isRunning) return;
    _isRunning = true;
    while (!_isDisposed) {
      if (_wantsPause != _isPaused) {
        _isPaused = _wantsPause;
        await (_isPaused
            ? _guard(_controller.pause, 'pausing')
            : _guard(_controller.resume, 'resuming'));
      } else if (_wantsRecovery && !_isPaused) {
        _wantsRecovery = false;
        await _guard(_controller.recover, 'recovering');
      } else {
        break;
      }
    }
    _isRunning = false;
  }

  Future<void> _guard(FutureOr<void> Function() action, String verb) =>
      guardController(_controller, action, verb);

  /// Stops reacting. Does not dispose the controller.
  ///
  /// If [resumes] is set, a controller that was paused here is resumed,
  /// because somebody else goes on using it.
  void dispose({required bool resumes}) {
    _grace?.cancel();
    _app.dispose();
    online = null;
    _wantsRecovery = false;
    if (resumes) {
      _setPaused(false);
    } else {
      _isDisposed = true;
    }
  }
}

/// Runs [action] and reports its error to [FlutterError.reportError], so a
/// failing hook never takes the widget tree down and never gets lost.
Future<void> guardController(
  TrooperController controller,
  FutureOr<void> Function() action,
  String verb,
) async {
  try {
    await action();
  } catch (error, stackTrace) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'trooper_flutter',
        context: ErrorDescription('while $verb ${controller.runtimeType}'),
      ),
    );
  }
}
