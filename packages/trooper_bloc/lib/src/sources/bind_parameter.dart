import 'package:trooper/trooper.dart';

/// Fixes the parameter of an [Accessor].
extension BindParameter<T, P extends Parameter> on Accessor<T, P> {
  /// Returns this resource with its [parameter] filled in, ready for `watch`:
  ///
  /// ```dart
  /// late final results = watch(store.search.at((query: 'dart')));
  /// ```
  ///
  /// The parameter belongs to requests, not to the state: a trooper without
  /// keys has one state, which always shows the parameter requested last. To
  /// show several parameters at the same time, use a keyed trooper.
  Accessor<T, ()> at(P parameter) => _BoundAccessor(this, parameter);
}

final class _BoundAccessor<T, P extends Parameter> implements Accessor<T, ()> {
  const _BoundAccessor(this._source, this._parameter);

  final Accessor<T, P> _source;
  final P _parameter;

  @override
  StatefulStream<T> get stream => _source.stream;

  @override
  StatefulStream<T> watch({()? initialParameter, bool eager = false}) =>
      _source.watch(
        initialParameter: initialParameter == null ? null : _parameter,
        eager: eager,
      );

  @override
  Future<T> get(() parameter, {bool forceRefresh = false}) =>
      _source.get(_parameter, forceRefresh: forceRefresh);

  @override
  Future<T> refresh(() parameter) => _source.refresh(_parameter);

  @override
  void trigger(() parameter, {bool forceRefresh = false}) =>
      _source.trigger(_parameter, forceRefresh: forceRefresh);

  @override
  StatefulData<T> current() => _source.current();

  @override
  T? currentData() => _source.currentData();

  @override
  void invalidate() => _source.invalidate();

  @override
  bool operator ==(Object other) =>
      other is _BoundAccessor &&
      other._source == _source &&
      other._parameter == _parameter;

  @override
  int get hashCode => Object.hash(_source, _parameter);
}
