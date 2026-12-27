import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/types/parameter.dart';

/// Binds a parameter to an [Accessor].
extension AccessorAt<T, P extends Parameter> on Accessor<T, P> {
  /// This resource with [parameter] already chosen.
  ///
  /// Hand the result to widgets and blocs: they need no parameter, and a wrong
  /// or missing one is a compile-time error here instead of a failure later.
  ///
  /// ```dart
  /// final Accessor<List<Book>, ()> dogs = controller.search.at((query: 'dogs'));
  /// final books = await dogs.get(());
  /// ```
  ///
  /// Two accessors of the same resource and an equal parameter are equal, so
  /// calling [at] on every build is fine.
  ///
  /// A resource without a key has one state. When someone loads
  /// `search.at((query: 'dogs'))`, everyone who watches
  /// `search.at((query: 'cats'))` sees dogs as well. Use a keyed query to show
  /// several parameters at the same time.
  Accessor<T, ()> at(P parameter) {
    final accessor = this;
    // Already bound, or never had a parameter.
    if (accessor is Accessor<T, ()>) return accessor as Accessor<T, ()>;
    return _BoundAccessor(this, parameter);
  }
}

final class _BoundAccessor<T, P extends Parameter> implements Accessor<T, ()> {
  const _BoundAccessor(this._accessor, this._parameter);

  final Accessor<T, P> _accessor;
  final P _parameter;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BoundAccessor<T, P> &&
          other._accessor == _accessor &&
          other._parameter == _parameter;

  @override
  int get hashCode => Object.hash(_accessor, _parameter);

  @override
  StatefulStream<T> get stream => _accessor.stream;

  @override
  StatefulStream<T> watch({()? initialParameter, bool eager = false}) =>
      _accessor.watch(
        initialParameter: initialParameter == null ? null : _parameter,
        eager: eager,
      );

  @override
  Future<T> get(() parameter, {bool forceRefresh = false}) =>
      _accessor.get(_parameter, forceRefresh: forceRefresh);

  @override
  Future<T> refresh(() parameter) => _accessor.refresh(_parameter);

  @override
  void trigger(() parameter, {bool forceRefresh = false}) =>
      _accessor.trigger(_parameter, forceRefresh: forceRefresh);

  @override
  StatefulData<T> current() => _accessor.current();

  @override
  T? currentData() => _accessor.currentData();

  @override
  void invalidate() => _accessor.invalidate();
}
