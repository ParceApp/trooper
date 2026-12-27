import 'package:flutter/foundation.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';

/// A part of the data of another accessor.
final class SelectedAccessor<R, T> implements DerivedAccessor<R> {
  const SelectedAccessor(this._source, this._selector);

  final Accessor<T, ()> _source;
  final R Function(T data) _selector;

  StatefulStream<R> _select(StatefulStream<T> stream) =>
      StatefulStream(stream.mapData(_selector), currentStateProvider: current);

  @override
  StatefulStream<R> get stream => _select(_source.stream);

  @override
  StatefulStream<R> watch({()? initialParameter, bool eager = false}) =>
      _select(_source.watch(initialParameter: initialParameter, eager: eager));

  @override
  StatefulData<R> current() => _source.current().select(_selector);

  @override
  R? currentData() => current().dataOrNull;

  @override
  Future<R> get(() parameter, {bool forceRefresh = false}) async =>
      _selector(await _source.get(parameter, forceRefresh: forceRefresh));

  @override
  Future<R> refresh(() parameter) async =>
      _selector(await _source.refresh(parameter));

  @override
  void trigger(() parameter, {bool forceRefresh = false}) =>
      _source.trigger(parameter, forceRefresh: forceRefresh);

  @override
  void invalidate() => _source.invalidate();

  @override
  SourceBinding<R> bind(VoidCallback onChange) =>
      _SelectedBinding<R, T>(SourceBinding(_source, onChange), _selector);
}

final class _SelectedBinding<R, T> implements SourceBinding<R> {
  _SelectedBinding(this._source, this._selector);

  final SourceBinding<T> _source;
  R Function(T data) _selector;
  (T, R)? _latest;

  /// Runs the selector once per data. A selector that builds a new list gives
  /// the same one while the data is only refreshing, so nothing rebuilds.
  R _select(T data) {
    if (_latest case (final input, final output) when identical(input, data)) {
      return output;
    }
    final output = _selector(data);
    _latest = (data, output);
    return output;
  }

  @override
  Snapshot<R> get snapshot {
    final Snapshot(:state, :value) = _source.snapshot;
    return Snapshot(
      state.select(_select),
      value == null ? null : (_select(value.$1),),
    );
  }

  @override
  bool update(Accessor<R, ()> source) {
    if (source is! SelectedAccessor<R, T>) return false;
    if (!_source.update(source._source)) return false;
    if (source._selector != _selector) _latest = null;
    _selector = source._selector;
    return true;
  }

  @override
  void retry() => _source.retry();

  @override
  void dispose() => _source.dispose();
}

extension<T> on StatefulData<T> {
  StatefulData<R> select<R>(R Function(T data) selector) => switch (this) {
    DataInitial() => DataInitial<R>(),
    DataLoading(:final progress) => DataLoading<R>(progress: progress),
    DataRefreshing(:final data, :final progress, :final metadata) =>
      DataRefreshing<R>(selector(data), progress: progress, metadata: metadata),
    DataLoaded(:final data, :final metadata) => DataLoaded<R>(
      selector(data),
      metadata: metadata,
    ),
    DataError(:final error, :final stackTrace, :final staleData) =>
      DataError<R>(
        error,
        stackTrace: stackTrace,
        staleData: staleData == null ? null : selector(staleData),
      ),
  };
}
