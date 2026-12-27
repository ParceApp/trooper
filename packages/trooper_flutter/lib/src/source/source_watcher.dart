import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';

/// Watches the [source] of a widget for as long as the widget is mounted.
mixin SourceWatcher<T, W extends StatefulWidget> on State<W> {
  late SourceBinding<T> _binding;

  /// What the widget configures now.
  Accessor<T, ()> get source;

  /// What to show now.
  Snapshot<T> get snapshot => _snapshot;
  late Snapshot<T> _snapshot;

  /// Called after [snapshot] moved on from [previous] without a rebuild.
  void onSnapshot(Snapshot<T> previous);

  /// Loads again what failed.
  void retry() {
    if (mounted) _binding.retry();
  }

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_binding.update(source)) {
      _snapshot = _binding.snapshot;
    } else {
      final previous = _binding;
      _bind();
      previous.dispose();
    }
  }

  @override
  void dispose() {
    _binding.dispose();
    super.dispose();
  }

  void _bind() {
    final binding = SourceBinding(source, _onChange);
    try {
      _snapshot = binding.snapshot;
    } catch (_) {
      // Flutter never disposes a widget whose selector threw at the start.
      binding.dispose();
      rethrow;
    }
    _binding = binding;
  }

  void _onChange() {
    if (!mounted) return;
    final previous = _snapshot;
    _snapshot = _binding.snapshot;
    onSnapshot(previous);
  }
}
