import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/previous_data.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_watcher.dart';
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
/// data. Once there is data, it stays: a reload or a failed refresh does not
/// replace it with a spinner or an error page. If old data must not be shown,
/// set [StalePolicy.discardStaleOnRefresh] in the controller.
///
/// It takes every source that needs no further parameter:
///
/// ```dart
/// c.feed                                 // a query without parameter
/// c.users[id]                            // one key of a keyed query
/// c.search.withParams((term: 'dart'))    // a query with its parameter
/// c.cart.select((c) => c.total)          // a part of the data
/// c.user.and(c.orders)                   // two sources at once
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
    this.switching,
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
  /// Loads like the default constructor. The state keeps old data as well: a
  /// reload is [DataRefreshing], and a failed refresh is a [DataError] with
  /// `staleData`. Match that case first, as above.
  const TrooperBuilder.state(
    this.source, {
    required Widget Function(BuildContext context, StatefulData<T> state)
    this._builder,
    this.switching,
    super.key,
  }) : data = null,
       loading = null,
       error = null;

  /// What to show.
  final Accessor<T, ()> source;

  /// Builds the data; `null` for [TrooperBuilder.state].
  final Widget Function(BuildContext context, T data)? data;

  /// Replaces [TrooperDefaults.loading] here.
  ///
  /// Like [data], it returns a sliver if this widget is among slivers.
  final TrooperLoadingBuilder? loading;

  /// Replaces [TrooperDefaults.error] here.
  ///
  /// Only called while there is no data. Call `retry` to load again. Like
  /// [data], it returns a sliver if this widget is among slivers.
  final TrooperErrorBuilder? error;

  /// What to show when [source] changes to another key or parameter, until the
  /// new one has loaded.
  ///
  /// Gets the data that was on the screen before. Without this, the builder
  /// shows the loading widget, as for the first load.
  ///
  /// ```dart
  /// TrooperBuilder(
  ///   c.books[genre],
  ///   data: (context, books) => BookList(books),
  ///   switching: (context, previous) =>
  ///       Opacity(opacity: 0.5, child: BookList(previous)),
  /// )
  /// ```
  ///
  /// Not called for data that was cleared, for example on logout. Like [data],
  /// it returns a sliver if this widget is among slivers.
  final Widget Function(BuildContext context, T previous)? switching;

  final Widget Function(BuildContext context, StatefulData<T> state)? _builder;

  @override
  State<TrooperBuilder<T>> createState() => _TrooperBuilderState<T>();
}

class _TrooperBuilderState<T> extends State<TrooperBuilder<T>>
    with SourceWatcher<T, TrooperBuilder<T>> {
  @override
  Accessor<T, ()> get source => widget.source;

  /// What the widget showed before its source changed, until the new source
  /// has an answer.
  PreviousData<T>? _previous;

  @override
  void onSourceChanged(Accessor<T, ()> old, Snapshot<T> previous) {
    if (snapshot.state is! DataInitial && snapshot.state is! DataLoading ||
        widget.switching == null) {
      _forgetPrevious();
    } else if (previous.value case (final data,)) {
      _previous = PreviousData(
        data,
        old,
        onGone: () {
          if (mounted) setState(_forgetPrevious);
        },
      );
    }
  }

  void _forgetPrevious() {
    _previous?.dispose();
    _previous = null;
  }

  @override
  void dispose() {
    _forgetPrevious();
    super.dispose();
  }

  @override
  void onSnapshot(Snapshot<T> previous) {
    final isAnswered = _previous != null && snapshot.state is! DataLoading;
    if (isAnswered) _forgetPrevious();
    if (isAnswered || _looksDifferent(previous, snapshot)) setState(() {});
    if (widget._builder != null || snapshot.value == null) return;
    for (final failure in snapshot.failuresSince(previous)) {
      if (!mounted) return;
      ResolvedDefaults.read(
        context,
      )?.onRefreshError?.call(context, failure, retry);
    }
  }

  bool _looksDifferent(Snapshot<T> a, Snapshot<T> b) => widget._builder != null
      ? a.state != b.state
      : a.value != b.value ||
            b.value == null && a.state.errorOrNull != b.state.errorOrNull;

  @override
  Widget build(BuildContext context) {
    final Snapshot(:state, :value) = snapshot;
    if ((_previous, widget.switching) case (
      final previous?,
      final switching?,
    )) {
      return switching(context, previous.data);
    }
    if (widget._builder case final builder?) return builder(context, state);
    if (value != null) return widget.data!(context, value.$1);
    return switch (state) {
      DataError(:final error) =>
        widget.error?.call(context, error, retry) ??
            DefaultErrorView(error, retry: retry),
      _ => widget.loading?.call(context) ?? const DefaultLoadingView(),
    };
  }
}
