import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';

/// Watches the [source] of a widget for as long as the widget is mounted.
mixin SourceWatcher<T, W extends StatefulWidget> on State<W> {
  late SourceBinding<T> _binding;
  late Accessor<T, ()> _source;

  /// What the widget configures now.
  Accessor<T, ()> get source;

  /// What to show now.
  Snapshot<T> get snapshot => _snapshot;
  late Snapshot<T> _snapshot;

  /// Called after [snapshot] moved on from [previous] without a rebuild.
  void onSnapshot(Snapshot<T> previous);

  /// Called while the widget rebuilds with another source.
  ///
  /// [previous] is the last snapshot of [old], and [snapshot] is already that
  /// of the new [source].
  void onSourceChanged(Accessor<T, ()> old, Snapshot<T> previous) {}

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
    final (oldSource, oldBinding, previous) = (_source, _binding, _snapshot);
    if (oldBinding.update(source)) {
      _source = source;
      _snapshot = oldBinding.snapshot;
    } else {
      _bind();
      onSourceChanged(oldSource, previous);
      oldBinding.dispose();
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
    _source = source;
  }

  void _onChange() {
    if (!mounted) return;
    final previous = _snapshot;
    _snapshot = _binding.snapshot;
    onSnapshot(previous);
  }
}
