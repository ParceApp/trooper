import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:trooper_flutter/src/widgets/trooper_defaults.dart';

/// The app-wide loading widget, or a plain spinner.
class DefaultLoadingView extends StatelessWidget {
  const DefaultLoadingView({super.key});

  @override
  Widget build(BuildContext context) => FitParent(
    child:
        ResolvedDefaults.of(context)?.loading?.call(context) ??
        const Center(child: _Spinner()),
  );
}

/// The app-wide error widget, or a plain retry button.
class DefaultErrorView extends StatelessWidget {
  const DefaultErrorView(this.error, {required this.retry, super.key});

  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => FitParent(
    child:
        ResolvedDefaults.of(context)?.error?.call(context, error, retry) ??
        Center(child: _RetryButton(error, retry: retry)),
  );
}

/// Turns the box widget [child] into a sliver where a sliver is needed, so
/// that the defaults work inside a `CustomScrollView` as well.
class FitParent extends StatelessWidget {
  const FitParent({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      switch (context.findAncestorRenderObjectOfType<RenderObject>()) {
        RenderObjectWithChildMixin<RenderSliver>() ||
        ContainerRenderObjectMixin<
          RenderSliver,
          ContainerParentDataMixin<RenderSliver>
        >() => SliverToBoxAdapter(child: child),
        _ => child,
      };
}

const double _iconSize = 36;

class _Spinner extends StatefulWidget {
  const _Spinner();

  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: RotationTransition(
      turns: _rotation,
      child: CustomPaint(
        size: const Size.square(_iconSize),
        painter: _ArcPainter(color: _colorOf(context), hasArrow: false),
      ),
    ),
  );
}

class _RetryButton extends StatefulWidget {
  const _RetryButton(this.error, {required this.retry});

  final Object error;
  final VoidCallback retry;

  @override
  State<_RetryButton> createState() => _RetryButtonState();
}

class _RetryButtonState extends State<_RetryButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final color = _colorOf(context);
    final button = Semantics(
      button: true,
      label: 'Retry',
      textDirection: TextDirection.ltr,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.retry(),
          ),
        },
        onShowFocusHighlight: (isFocused) =>
            setState(() => _isFocused = isFocused),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.retry,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: _isFocused ? Border.all(color: color, width: 2) : null,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: CustomPaint(
                size: const Size.square(_iconSize),
                painter: _ArcPainter(color: color, hasArrow: true),
              ),
            ),
          ),
        ),
      ),
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: !kDebugMode ? button : _withDetails(button, color),
    );
  }

  /// Only for developers: errors are rarely written for users.
  Widget _withDetails(Widget button, Color color) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 280),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        Text(
          '${widget.error}\n(Shown in debug mode only. Set your own error view '
          'with TrooperDefaults.)',
          maxLines: 6,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
          style: TextStyle(
            inherit: false,
            color: color,
            fontSize: 12,
            textBaseline: TextBaseline.alphabetic,
          ),
        ),
      ],
    ),
  );
}

Color _colorOf(BuildContext context) =>
    IconTheme.of(context).color ?? const Color(0xFF757575);

/// Three quarters of a circle, with an arrow head for "try again".
class _ArcPainter extends CustomPainter {
  const _ArcPainter({required this.color, required this.hasArrow});

  final Color color;
  final bool hasArrow;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2 - 4;
    final center = size.center(Offset.zero);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      0,
      math.pi * 1.5,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    if (!hasArrow) return;
    // The arc ends at the top and runs clockwise.
    final tip = center.translate(0, -radius);
    canvas.drawPath(
      Path()
        ..moveTo(tip.dx, tip.dy - 6)
        ..lineTo(tip.dx + 7, tip.dy)
        ..lineTo(tip.dx, tip.dy + 6)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_ArcPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.hasArrow != hasArrow;
}
