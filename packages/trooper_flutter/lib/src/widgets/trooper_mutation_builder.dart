import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';

/// A button or form that runs a [TrooperMutation].
///
/// ```dart
/// TrooperMutationBuilder(
///   c.addTodo,
///   onSuccess: (context, todo) => Navigator.of(context).pop(),
///   onError: (context, error) => showError(context, error),
///   builder: (context, state, run) => FilledButton(
///     onPressed: state.isLoading ? null : () => run((title: _title.text)),
///     child: const Text('Save'),
///   ),
/// )
/// ```
///
/// `run` never throws: a failure is in `state` and goes to [onError]. While a
/// run is going on, further calls do nothing, so a double tap saves once.
///
/// `state` belongs to this widget alone. Two rows that delete with the same
/// mutation do not show each other's spinner.
class TrooperMutationBuilder<T, P extends Parameter> extends StatefulWidget {
  /// Runs [mutation] from the widgets that [builder] returns.
  const TrooperMutationBuilder(
    this.mutation, {
    required this.builder,
    this.onSuccess,
    this.onError,
    super.key,
  });

  /// What to run.
  final TrooperMutation<T, P> mutation;

  /// Builds the button or form.
  final Widget Function(
    BuildContext context,
    StatefulData<T> state,
    void Function(P parameter) run,
  )
  builder;

  /// Called after a successful run, unless this widget is gone by then.
  final void Function(BuildContext context, T result)? onSuccess;

  /// Called after a failed run, unless this widget is gone by then.
  ///
  /// Not called for a cancelled run.
  final void Function(BuildContext context, Object error)? onError;

  @override
  State<TrooperMutationBuilder<T, P>> createState() =>
      _TrooperMutationBuilderState<T, P>();
}

class _TrooperMutationBuilderState<T, P extends Parameter>
    extends State<TrooperMutationBuilder<T, P>> {
  StatefulData<T> _state = DataInitial<T>();

  Future<void> _run(P parameter) async {
    if (!mounted || _state.isLoading) return;
    setState(() => _state = DataLoading<T>());
    final T result;
    try {
      result = await widget.mutation(parameter);
    } catch (error, stackTrace) {
      if (!mounted) return;
      if (error is TrooperCancelledException) {
        setState(() => _state = DataInitial<T>());
        return;
      }
      setState(() => _state = DataError<T>(error, stackTrace: stackTrace));
      widget.onError?.call(context, error);
      return;
    }
    if (!mounted) return;
    setState(() => _state = DataLoaded<T>(result));
    widget.onSuccess?.call(context, result);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _state, _run);
}
