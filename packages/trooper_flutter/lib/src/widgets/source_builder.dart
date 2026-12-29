import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/previous_data.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_watcher.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/src/widgets/trooper_builder.dart';
import 'package:trooper_flutter/src/widgets/trooper_defaults.dart';

/// Watches a source and builds it. The working part of every [TrooperBuilder],
/// which only finds out what the source is.
class SourceBuilder<T> extends StatefulWidget {
  /// Shows [source] with [builder] if it is set, otherwise with [data].
  const SourceBuilder(
    this.source, {
    required this.data,
    required this.builder,
    required this.loading,
    required this.error,
    required this.switching,
    super.key,
  }) : assert((data == null) != (builder == null));

  final Accessor<T, ()> source;
  final Widget Function(BuildContext context, T data)? data;
  final Widget Function(BuildContext context, StatefulData<T> state)? builder;
  final TrooperLoadingBuilder? loading;
  final TrooperErrorBuilder? error;
  final Widget Function(BuildContext context, T previous)? switching;

  @override
  State<SourceBuilder<T>> createState() => _SourceBuilderState<T>();
}

class _SourceBuilderState<T> extends State<SourceBuilder<T>>
    with SourceWatcher<T, SourceBuilder<T>> {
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
    if (widget.builder != null || snapshot.value == null) return;
    for (final failure in snapshot.failuresSince(previous)) {
      if (!mounted) return;
      ResolvedDefaults.read(
        context,
      )?.onRefreshError?.call(context, failure, retry);
    }
  }

  bool _looksDifferent(Snapshot<T> a, Snapshot<T> b) => widget.builder != null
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
    if (widget.builder case final builder?) return builder(context, state);
    if (value != null) return widget.data!(context, value.$1);
    return switch (state) {
      DataError(:final error) =>
        widget.error?.call(context, error, retry) ??
            DefaultErrorView(error, retry: retry),
      _ => widget.loading?.call(context) ?? const DefaultLoadingView(),
    };
  }
}
