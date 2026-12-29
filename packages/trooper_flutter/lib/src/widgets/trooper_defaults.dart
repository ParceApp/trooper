import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';

/// Builds what to show while there is no data yet.
typedef TrooperLoadingBuilder = Widget Function(BuildContext context);

/// Builds what to show when loading failed and there is no data.
///
/// Call [retry] to load again.
typedef TrooperErrorBuilder =
    Widget Function(BuildContext context, Object error, VoidCallback retry);

/// Reacts to a failed refresh while the old data stays visible.
typedef TrooperRefreshErrorCallback =
    void Function(BuildContext context, Object error, VoidCallback retry);

/// How your app shows loading and errors, declared once.
///
/// ```dart
/// TrooperDefaults(
///   loading: (context) => const Center(child: CircularProgressIndicator()),
///   error: (context, error, retry) => ErrorCard(error, onRetry: retry),
///   onRefreshError: (context, error, retry) =>
///       ScaffoldMessenger.of(context).showSnackBar(
///         const SnackBar(content: Text('Could not refresh')),
///       ),
///   child: MaterialApp(home: HomePage()),
/// )
/// ```
///
/// Everything is optional, and so is this widget. Without it, there is a plain
/// spinner and a plain retry button. A nested [TrooperDefaults] replaces only
/// what it sets.
class TrooperDefaults extends StatefulWidget {
  /// Sets the defaults for [child].
  const TrooperDefaults({
    required this.child,
    this.loading,
    this.error,
    this.onRefreshError,
    super.key,
  });

  /// What to show while there is no data yet.
  ///
  /// Return a normal box widget. Where a sliver is needed, it is adapted.
  final TrooperLoadingBuilder? loading;

  /// What to show when loading failed and there is no data.
  ///
  /// Return a normal box widget. Where a sliver is needed, it is adapted.
  final TrooperErrorBuilder? error;

  /// Called when a refresh failed while the old data stays visible, for
  /// example to show a snack bar.
  ///
  /// Called once per failure, no matter how many widgets show the source.
  final TrooperRefreshErrorCallback? onRefreshError;

  /// The part of the app that uses these defaults, usually all of it.
  final Widget child;

  @override
  State<TrooperDefaults> createState() => _TrooperDefaultsState();
}

class _TrooperDefaultsState extends State<TrooperDefaults> {
  final Set<DataError<Object?>> _reported = Set.identity();

  void _reportOnce(
    BuildContext context,
    DataError<Object?> failure,
    VoidCallback retry,
  ) {
    if (!_reported.add(failure)) return;
    // All widgets of the source report the same failure before the next frame.
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => _reported.clear())
      ..ensureVisualUpdate();
    widget.onRefreshError?.call(context, failure.error, retry);
  }

  @override
  Widget build(BuildContext context) {
    final outer = ResolvedDefaults.of(context);
    return ResolvedDefaults(
      loading: widget.loading ?? outer?.loading,
      error: widget.error ?? outer?.error,
      onRefreshError: widget.onRefreshError == null
          ? outer?.onRefreshError
          : _reportOnce,
      child: widget.child,
    );
  }
}

/// The defaults of all [TrooperDefaults] above, merged.
class ResolvedDefaults extends InheritedWidget {
  const ResolvedDefaults({
    required this.loading,
    required this.error,
    required this.onRefreshError,
    required super.child,
    super.key,
  });

  static ResolvedDefaults? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ResolvedDefaults>();

  /// For callbacks, which need no rebuild when the defaults change.
  static ResolvedDefaults? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ResolvedDefaults>();

  final TrooperLoadingBuilder? loading;
  final TrooperErrorBuilder? error;
  final void Function(
    BuildContext context,
    DataError<Object?> failure,
    VoidCallback retry,
  )?
  onRefreshError;

  @override
  bool updateShouldNotify(ResolvedDefaults oldWidget) =>
      oldWidget.loading != loading ||
      oldWidget.error != error ||
      oldWidget.onRefreshError != onRefreshError;
}
