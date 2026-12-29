import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/scope/trooper_scope.dart';
import 'package:trooper_flutter/src/widgets/source_builder.dart';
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
/// Like `BlocBuilder`, [TrooperBuilder.of] finds the controller on its own:
///
/// ```dart
/// TrooperBuilder.of(
///   (ArticleController c) => c.feed,
///   data: (context, feed) => FeedList(feed),
/// )
/// ```
///
/// The widget rebuilds when what it shows changes. A refresh that returns
/// equal data causes no rebuild, so give your models a `==`.
///
/// Dart infers both types. [T] is the type of the data. [C] is the type of the
/// controller and matters only for [TrooperBuilder.of] and
/// [TrooperBuilder.stateOf].
class TrooperBuilder<C extends TrooperController, T> extends StatelessWidget {
  /// Shows [data], or a loading or error widget as long as there is none.
  const TrooperBuilder(
    Accessor<T, ()> this.source, {
    required Widget Function(BuildContext context, T data) this.data,
    this.loading,
    this.error,
    this.switching,
    super.key,
  }) : _sourceOf = null,
       controller = null,
       _builder = null;

  /// Takes the controller from the closest [TrooperScope] above, or
  /// [controller] if you pass one.
  ///
  /// [source] chooses what to show of it. Name the type of the controller
  /// there, the type of the data follows from it. If you forget it, the editor
  /// reports that `c` can be `null`.
  ///
  /// ```dart
  /// TrooperBuilder.of(
  ///   (ArticleController c) => c.feed,
  ///   data: (context, feed) => FeedList(feed),
  /// )
  /// ```
  ///
  /// With a [controller] of your own, `c` needs no type:
  ///
  /// ```dart
  /// TrooperBuilder.of(
  ///   (c) => c.feed,
  ///   controller: articles,
  ///   data: (context, feed) => FeedList(feed),
  /// )
  /// ```
  ///
  /// [source] runs in every build, so it only names a source and creates
  /// nothing. Throws a [FlutterError] that explains the fix if there is neither
  /// a scope above nor a [controller].
  const TrooperBuilder.of(
    Accessor<T, ()> Function(C controller) source, {
    required Widget Function(BuildContext context, T data) this.data,
    this.controller,
    this.loading,
    this.error,
    this.switching,
    super.key,
  }) : _sourceOf = source,
       source = null,
       _builder = null;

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
    Accessor<T, ()> this.source, {
    required Widget Function(BuildContext context, StatefulData<T> state)
    this._builder,
    this.switching,
    super.key,
  }) : _sourceOf = null,
       controller = null,
       data = null,
       loading = null,
       error = null;

  /// Gives you the complete state like [TrooperBuilder.state], and finds the
  /// controller like [TrooperBuilder.of].
  const TrooperBuilder.stateOf(
    Accessor<T, ()> Function(C controller) source, {
    required Widget Function(BuildContext context, StatefulData<T> state)
    this._builder,
    this.controller,
    this.switching,
    super.key,
  }) : _sourceOf = source,
       source = null,
       data = null,
       loading = null,
       error = null;

  /// What to show; `null` for [TrooperBuilder.of] and [TrooperBuilder.stateOf].
  final Accessor<T, ()>? source;

  final Accessor<T, ()> Function(C controller)? _sourceOf;

  /// The controller for [TrooperBuilder.of] and [TrooperBuilder.stateOf], or
  /// `null` to use the one from the [TrooperScope].
  ///
  /// Whoever created it also disposes it.
  final C? controller;

  /// Builds the data; `null` for [TrooperBuilder.state] and
  /// [TrooperBuilder.stateOf].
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

  /// What to show when the source changes to another key or parameter, until
  /// the new one has loaded.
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
  Widget build(BuildContext context) => SourceBuilder(
    source ?? _sourceOf!(controller ?? context.trooper<C>()),
    data: data,
    builder: _builder,
    loading: loading,
    error: error,
    switching: switching,
  );
}
