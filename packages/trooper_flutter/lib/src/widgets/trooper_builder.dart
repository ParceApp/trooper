import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/src/widgets/trooper_defaults.dart';

/// Shows the data of a query, a stream or any other [Accessor].
///
/// ```dart
/// TrooperBuilder(
///   c.feed,
///   data: (context, feed) => FeedList(feed),
/// )
/// ```
///
/// That is a complete screen. The builder loads the source when it appears and
/// shows the loading and error widgets of [TrooperDefaults] while there is no
/// data. Once there is data, it stays: a reload or a failed refresh never
/// replaces it with a spinner or an error page.
///
/// It takes every source that needs no further parameter:
///
/// ```dart
/// c.feed                          // a query without parameter
/// c.users[id]                     // one key of a keyed query
/// c.search.at((query: 'dart'))    // a query with its parameter
/// c.cart.select((c) => c.total)   // a part of the data
/// c.user.and(c.orders)            // two sources at once
/// ```
///
/// Passing `c.search` without its parameter does not compile.
///
/// The widget rebuilds when what it shows changes. A refresh that returns
/// equal data causes no rebuild, so give your models a `==`.
class TrooperBuilder<T> extends StatefulWidget {
  /// Shows [data], or a loading or error widget as long as there is none.
  const TrooperBuilder(
    this.source, {
    required Widget Function(BuildContext context, T data) this.data,
    this.loading,
    this.error,
    super.key,
  }) : _builder = null;

  /// Gives you the complete state, for screens that show more than the data.
  ///
  /// ```dart
  /// TrooperBuilder.state(
  ///   c.feed,
  ///   builder: (context, state) => switch (state) {
  ///     DataLoaded(:final data) || DataError(staleData: final data?) =>
  ///       FeedList(data, isBusy: state.isRefreshing, isOld: state.isError),
  ///     DataError(:final error) => FeedErrorPage(error),
  ///     DataLoading() || DataInitial() => const FeedSkeleton(),
  ///   },
  /// )
  /// ```
  ///
  /// Loads like the default constructor. The state never loses data either: a
  /// reload is always [DataRefreshing], and a failed refresh is a [DataError]
  /// with `staleData`. Match that case first, as above.
  const TrooperBuilder.state(
    this.source, {
    required Widget Function(BuildContext context, StatefulData<T> state)
    this._builder,
    super.key,
  }) : data = null,
       loading = null,
       error = null;

  /// What to show.
  final Accessor<T, ()> source;

  /// Builds the data; `null` for [TrooperBuilder.state].
  final Widget Function(BuildContext context, T data)? data;

  /// Replaces [TrooperDefaults.loading] here.
  final TrooperLoadingBuilder? loading;

  /// Replaces [TrooperDefaults.error] here.
  ///
  /// Only called while there is no data. Call `retry` to load again.
  final TrooperErrorBuilder? error;

  final Widget Function(BuildContext context, StatefulData<T> state)? _builder;

  @override
  State<TrooperBuilder<T>> createState() => _TrooperBuilderState<T>();
}

class _TrooperBuilderState<T> extends State<TrooperBuilder<T>> {
  late SourceBinding<T> _binding;
  late Snapshot<T> _snapshot;

  @override
  void initState() {
    super.initState();
    _binding = SourceBinding(widget.source, _onChange);
    _snapshot = _binding.snapshot;
  }

  @override
  void didUpdateWidget(TrooperBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_binding.update(widget.source)) {
      final previous = _binding;
      _binding = SourceBinding(widget.source, _onChange);
      previous.dispose();
    }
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
    final next = _binding.snapshot;
    if (widget._builder != null) {
      if (next.state != previous.state) setState(() => _snapshot = next);
      return;
    }
    if (_looksDifferent(previous, next)) {
      setState(() => _snapshot = next);
    } else {
      _snapshot = next;
    }
    final error = next.state.errorOrNull;
    if (error != null && next.value != null && next.state != previous.state) {
      ResolvedDefaults.read(
        context,
      )?.onRefreshError?.call(context, error, _retry);
    }
  }

  static bool _looksDifferent<T>(Snapshot<T> a, Snapshot<T> b) =>
      a.value != b.value ||
      b.value == null && a.state.errorOrNull != b.state.errorOrNull;

  void _retry() {
    if (mounted) _binding.retry();
  }

  @override
  Widget build(BuildContext context) {
    final Snapshot(:state, :value) = _snapshot;
    if (widget._builder case final builder?) return builder(context, state);
    if (value != null) return widget.data!(context, value.$1);
    return switch (state) {
      DataError(:final error) =>
        widget.error?.call(context, error, _retry) ??
            DefaultErrorView(error, retry: _retry),
      _ => widget.loading?.call(context) ?? const DefaultLoadingView(),
    };
  }
}
