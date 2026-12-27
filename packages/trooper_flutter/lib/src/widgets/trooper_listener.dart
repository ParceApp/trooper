import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';

/// Runs a callback when a source changes, for things that happen once:
/// navigation, a snack bar, haptic feedback.
///
/// ```dart
/// TrooperListener(
///   c.session,
///   onData: (context, session) {
///     if (session == null) Navigator.of(context).pushReplacementNamed('/login');
///   },
///   child: const HomePage(),
/// )
/// ```
///
/// Reports only what happens while this widget is mounted, never the state
/// that it finds. Loads the source like a `TrooperBuilder` and never rebuilds
/// its [child].
class TrooperListener<T> extends StatefulWidget {
  /// Listens to [source] while [child] is on the screen.
  const TrooperListener(
    this.source, {
    required this.child,
    this.onData,
    this.onError,
    super.key,
  });

  /// What to listen to.
  final Accessor<T, ()> source;

  /// Called when there is new data that differs from the previous data.
  final void Function(BuildContext context, T data)? onData;

  /// Called for every failed load, also when the old data stays visible.
  final void Function(BuildContext context, Object error)? onError;

  /// The widget below, which does not rebuild.
  final Widget child;

  @override
  State<TrooperListener<T>> createState() => _TrooperListenerState<T>();
}

class _TrooperListenerState<T> extends State<TrooperListener<T>> {
  late SourceBinding<T> _binding;
  late Snapshot<T> _snapshot;

  @override
  void initState() {
    super.initState();
    _binding = SourceBinding(widget.source, _onChange);
    _snapshot = _binding.snapshot;
  }

  @override
  void didUpdateWidget(TrooperListener<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_binding.update(widget.source)) return;
    final previous = _binding;
    _binding = SourceBinding(widget.source, _onChange);
    previous.dispose();
    _snapshot = _binding.snapshot;
  }

  @override
  void dispose() {
    _binding.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    final previous = _snapshot;
    final next = _snapshot = _binding.snapshot;
    if (next.state.errorOrNull case final error?) {
      if (next.state != previous.state) widget.onError?.call(context, error);
    } else if (next.value case (
      final data,
    ) when next.value != previous.value) {
      widget.onData?.call(context, data);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
