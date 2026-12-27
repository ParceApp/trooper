import 'package:flutter/foundation.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/snapshot.dart';
import 'package:trooper_flutter/src/source/source_binding.dart';

/// Two accessors as one.
final class JoinedAccessor<A, B> implements DerivedAccessor<(A, B)> {
  const JoinedAccessor(this._first, this._second);

  final Accessor<A, ()> _first;
  final Accessor<B, ()> _second;

  StatefulStream<(A, B)> _join(
    StatefulStream<A> a,
    StatefulStream<B> b,
  ) => StatefulStream(
    Stream.multi((listener) {
      listener.addSync(current());
      void emit(Object? _) => listener.add(current());
      var open = 2;
      void done() {
        if (--open == 0) listener.close();
      }

      final subscriptions = [
        a.skipCurrent().listen(emit, onError: listener.addError, onDone: done),
        b.skipCurrent().listen(emit, onError: listener.addError, onDone: done),
      ];
      listener.onCancel = () =>
          Future.wait(subscriptions.map((s) => s.cancel()));
    }, isBroadcast: true),
    currentStateProvider: current,
  );

  @override
  StatefulStream<(A, B)> get stream => _join(_first.stream, _second.stream);

  @override
  StatefulStream<(A, B)> watch({()? initialParameter, bool eager = false}) =>
      _join(
        _first.watch(initialParameter: initialParameter, eager: eager),
        _second.watch(initialParameter: initialParameter, eager: eager),
      );

  @override
  StatefulData<(A, B)> current() => Snapshot.after(
    null,
    _first.current(),
  ).and(Snapshot.after(null, _second.current())).state;

  @override
  (A, B)? currentData() => current().dataOrNull;

  @override
  Future<(A, B)> get(() parameter, {bool forceRefresh = false}) => _both(
    _first.get(parameter, forceRefresh: forceRefresh),
    _second.get(parameter, forceRefresh: forceRefresh),
  );

  @override
  Future<(A, B)> refresh(() parameter) =>
      _both(_first.refresh(parameter), _second.refresh(parameter));

  @override
  void trigger(() parameter, {bool forceRefresh = false}) {
    _first.trigger(parameter, forceRefresh: forceRefresh);
    _second.trigger(parameter, forceRefresh: forceRefresh);
  }

  @override
  void invalidate() {
    _first.invalidate();
    _second.invalidate();
  }

  @override
  SourceBinding<(A, B)> bind(VoidCallback onChange) {
    final first = SourceBinding<A>(_first, onChange);
    try {
      return _JoinedBinding<A, B>(first, SourceBinding<B>(_second, onChange));
    } catch (_) {
      first.dispose();
      rethrow;
    }
  }

  /// Waits for both, also if one fails. Then fails with the original error
  /// instead of a `ParallelWaitError`.
  static Future<(A, B)> _both<A, B>(Future<A> first, Future<B> second) async {
    await Future.wait([first, second]);
    return (await first, await second);
  }
}

final class _JoinedBinding<A, B> implements SourceBinding<(A, B)> {
  _JoinedBinding(this._first, this._second);

  final SourceBinding<A> _first;
  final SourceBinding<B> _second;

  @override
  Snapshot<(A, B)> get snapshot => _first.snapshot.and(_second.snapshot);

  @override
  bool update(Accessor<Object?, ()> source) =>
      source is JoinedAccessor<A, B> &&
      _first.update(source._first) &&
      _second.update(source._second);

  @override
  void retry() {
    _first.retry();
    _second.retry();
  }

  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
  }
}
