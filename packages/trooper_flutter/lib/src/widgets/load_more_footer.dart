import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/widgets/fallback_views.dart';
import 'package:trooper_flutter/src/widgets/trooper_defaults.dart';

/// The end of an infinite list: loads the next page when it becomes visible.
///
/// Put it after the last item:
///
/// ```dart
/// TrooperBuilder(
///   c.feed,
///   data: (context, feed) {
///     final items = feed.items;
///     return ListView.builder(
///       itemCount: items.length + 1,
///       itemBuilder: (context, index) => index < items.length
///           ? ArticleTile(items[index])
///           : LoadMoreFooter(c.feed),
///     );
///   },
/// )
/// ```
///
/// It also works directly in the `slivers` of a `CustomScrollView`.
///
/// It shows the loading widget while a page loads and the error widget with a
/// retry when one failed, both from [TrooperDefaults]. After the last page it
/// takes no space. If the first pages do not fill the screen, it goes on until
/// they do.
///
/// To load earlier than at the very end, call [LoadMore.fetchNextPage] from
/// the `itemBuilder` as well. Extra calls do no harm.
class LoadMoreFooter extends StatefulWidget {
  /// Loads the pages of [feed].
  const LoadMoreFooter(
    this.feed, {
    this.loading,
    this.error,
    this.end,
    super.key,
  });

  /// The feed of the list above.
  final LoadMore<Object?, Parameter, Object> feed;

  /// Replaces [TrooperDefaults.loading] here.
  final TrooperLoadingBuilder? loading;

  /// Replaces [TrooperDefaults.error] here.
  final TrooperErrorBuilder? error;

  /// What to show after the last page. Nothing by default.
  final Widget? end;

  @override
  State<LoadMoreFooter> createState() => _LoadMoreFooterState();
}

class _LoadMoreFooterState extends State<LoadMoreFooter> {
  StreamSubscription<void>? _subscription;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(LoadMoreFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.feed == oldWidget.feed) return;
    _subscription?.cancel().ignore();
    _listen();
  }

  void _listen() {
    _subscription = widget.feed.stream.skipCurrent().listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _subscription?.cancel().ignore();
    super.dispose();
  }

  void _loadNextPage() {
    if (mounted && !widget.feed.isDisposed) {
      widget.feed.fetchNextPage().ignore();
    }
  }

  /// Loads what failed: the next page, or the first one after a refresh.
  void _retry() {
    if (mounted && !widget.feed.isDisposed) widget.feed.recover();
  }

  @override
  Widget build(BuildContext context) => FitParent(child: _build(context));

  Widget _build(BuildContext context) {
    final state = widget.feed.current();
    final data = state.dataOrNull;
    final error = data?.nextPageError ?? state.errorOrNull;
    if (error != null) {
      return widget.error?.call(context, error, _retry) ??
          DefaultErrorView(error, retry: _retry);
    }
    if (data == null) return const SizedBox.shrink();
    if (!data.hasNextPage) return widget.end ?? const SizedBox.shrink();
    return _WhenVisible(
      onVisible: _loadNextPage,
      // Something without a size is never painted, and would load nothing.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 1, minHeight: 1),
        // Outside the visible area nothing loads yet, and an animation there
        // would keep the app drawing frames.
        child: TickerMode(
          enabled: data.isFetchingNextPage,
          child: widget.loading?.call(context) ?? const DefaultLoadingView(),
        ),
      ),
    );
  }
}

/// Calls [onVisible] after every frame that paints [child].
///
/// Lists build their children before they are visible, and a footer inside a
/// `SliverToBoxAdapter` is always built. Only painting tells the truth.
class _WhenVisible extends SingleChildRenderObjectWidget {
  const _WhenVisible({required this.onVisible, required super.child});

  final VoidCallback onVisible;

  @override
  _RenderWhenVisible createRenderObject(BuildContext context) =>
      _RenderWhenVisible(onVisible);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWhenVisible renderObject,
  ) => renderObject
    ..onVisible = onVisible
    ..markNeedsPaint();
}

class _RenderWhenVisible extends RenderProxyBox {
  _RenderWhenVisible(this.onVisible);

  VoidCallback onVisible;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onVisible();
    });
  }
}
