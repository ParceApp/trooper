import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/types/parameter.dart';

/// Binds a parameter to an [Accessor].
extension AccessorWithParams<T, P extends Parameter> on Accessor<T, P> {
  /// This resource, requested with [parameter].
  ///
  /// Hand the result to widgets and blocs: they need no parameter, and a wrong
  /// or missing one is a compile-time error here instead of a failure later.
  ///
  /// ```dart
  /// // Which book? Number 1. How? In German.
  /// final Accessor<Book, ()> book = c.book[1].withParams((language: 'de'));
  /// ```
  ///
  /// A parameter does not choose another object: all parameters share one
  /// state, and the data of a new parameter replaces the old data. Use the key
  /// of a keyed query for what is on screen at the same time, such as two books.
  ///
  /// Two accessors of the same resource and an equal parameter are equal, so
  /// calling this on every build is fine.
  Accessor<T, ()> withParams(P parameter) {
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
