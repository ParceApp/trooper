import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:trooper_bloc/src/effects/effects.dart';

/// Signature for effect listener callbacks.
typedef EffectWidgetListener<F> = void Function(BuildContext context, F effect);

/// Flutter widget that listens to one-off presentation [effects] emitted by a [Tloc] or [Tubit].
///
/// Executes [onEffect] in response to each emitted effect without causing widget rebuilds.
///
/// ### Example:
/// ```dart
/// TlocEffectListener<ProfileTloc, ProfileEffect>(
///   onEffect: (context, effect) => switch (effect) {
///     ShowToastEffect(:final message) => ScaffoldMessenger.of(context).showSnackBar(
///       SnackBar(content: Text(message)),
///     ),
///   },
///   child: const ProfileScreen(),
/// )
/// ```
class TlocEffectListener<B extends Effects<F>, F> extends StatefulWidget {
  /// Creates a [TlocEffectListener].
  const TlocEffectListener({
    required this.onEffect,
    required this.child,
    this.bloc,
    this.listenWhen,
    super.key,
  });

  /// Callback executed whenever an effect of type [F] is emitted.
  final EffectWidgetListener<F> onEffect;

  /// Optional condition callback to determine if [onEffect] should be called.
  final bool Function(F effect)? listenWhen;

  /// Optional explicit instance of [B]. If omitted, resolves [B] from the widget tree via [context.read].
  final B? bloc;

  /// The widget below this widget in the tree.
  final Widget child;

  @override
  State<TlocEffectListener<B, F>> createState() =>
      _TlocEffectListenerState<B, F>();
}

class _TlocEffectListenerState<B extends Effects<F>, F>
    extends State<TlocEffectListener<B, F>> {
  StreamSubscription<F>? _subscription;
  B? _resolvedBloc;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subscribe();
  }

  @override
  void didUpdateWidget(TlocEffectListener<B, F> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _subscribe();
  }

  /// Listens to the current bloc, unless that already happens.
  void _subscribe() {
    final bloc = widget.bloc ?? context.read<B>();
    if (identical(bloc, _resolvedBloc)) return;
    _resolvedBloc = bloc;
    _subscription?.cancel();
    _subscription = bloc.effects.listen(_onEffect);
  }

  void _onEffect(F effect) {
    if (!mounted) return;
    if (widget.listenWhen?.call(effect) ?? true) {
      widget.onEffect(context, effect);
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.bloc == null) {
      // Rebuilds, and thereby resubscribes, when the provided bloc is replaced.
      context.select<B, bool>((bloc) => identical(bloc, _resolvedBloc));
    }
    return widget.child;
  }
}
