import 'package:flutter/foundation.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_slot.dart';

/// Connects one widget to its source for as long as it is mounted.
abstract interface class SourceBinding<T> {
  /// Starts to watch [source] and loads it if needed.
  factory SourceBinding(Accessor<T, ()> source, VoidCallback onChange) =>
      source is DerivedAccessor<T>
      ? source.bind(onChange)
      : _SlotBinding<T>(source, onChange);

  /// What to show now.
  Snapshot<T> get snapshot;

  /// Continues with [source] if it is the same resource as before.
  ///
  /// Returns `false` if it is another one; then this binding must be disposed.
  bool update(Accessor<T, ()> source);

  /// Loads again what failed.
  void retry();

  /// Stops watching.
  void dispose();
}

/// An accessor that reads other accessors and has no state of its own.
abstract interface class DerivedAccessor<T> implements Accessor<T, ()> {
  /// Binds the underlying accessors.
  SourceBinding<T> bind(VoidCallback onChange);
}

final class _SlotBinding<T> implements SourceBinding<T> {
  _SlotBinding(this._source, this._onChange) {
    _slot.attach(_onChange);
  }

  final Accessor<T, ()> _source;
  final VoidCallback _onChange;
  late final SourceSlot<T> _slot = SourceSlot.of(_source);

  @override
  Snapshot<T> get snapshot => _slot.read();

  @override
  bool update(Accessor<T, ()> source) => source == _source;

  @override
  void retry() => _slot.retry();

  @override
  void dispose() => _slot.detach(_onChange);
}
