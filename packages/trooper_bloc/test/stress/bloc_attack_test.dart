// Adversarial tests for Tloc, Tubit, Effects and TlocEffectListener.
// Each test asserts the documented or expected behavior.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/trooper_bloc.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

Future<void> settle([int turns = 20]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

LocalTrooper<int, ()> counter() =>
    LocalTrooper(namespace: 'counter', initialValue: 0);

void main() {
  test('B-01 closing a Tubit with Effects closes the cubit', () async {
    final source = counter();
    final cubit = _EffectTubit(source);
    await settle();
    await cubit.close();
    final closed = cubit.isClosed;
    await source.dispose();
    expect(closed, isTrue, reason: 'Effects.close() never calls super.close()');
  });

  test('B-02 a closed Tubit with Effects derives no more states', () async {
    final source = counter();
    final cubit = _EffectTubit(source);
    await settle();
    await cubit.close();
    final before = cubit.derivations;
    source.set(1, ());
    await settle();
    await source.dispose();
    expect(cubit.derivations, before);
  });

  test('B-03 pausing twice needs only one resume', () async {
    // iOS sends inactive, hidden and paused before one resumed.
    final source = counter();
    final cubit = _IntTubit(source);
    await settle();
    cubit
      ..pause()
      ..pause()
      ..resume();
    source.set(5, ());
    await settle();
    final state = cubit.state;
    await cubit.close();
    await source.dispose();
    expect(state, 5);
  });

  test('B-04 resume shows only the latest value', () async {
    final source = counter();
    final cubit = _IntTubit(source);
    await settle();
    final states = <int>[];
    final sub = cubit.stream.listen(states.add);
    cubit.pause();
    for (var i = 1; i <= 5; i++) {
      source.set(i, ());
      await settle(1);
    }
    cubit.resume();
    await settle();
    await sub.cancel();
    await cubit.close();
    await source.dispose();
    expect(states, [5], reason: 'old values are replayed after resume');
  });

  test('B-05 a mounted Tubit works again after clearAll()', () async {
    final users = KeyedQueryTrooper<int, int, ()>(
      namespace: 'users',
      fetch: (k, _) async => k,
    );
    final cubit = _AccessorTubit(users[1]);
    await users.getKey(1, ());
    await settle();
    expect(cubit.state, 1);
    await users.clearAll(); // logout
    await settle();
    users.setKey(1, 42, ()); // next login
    await settle();
    final state = cubit.state;
    await cubit.close();
    await users.dispose();
    expect(state, 42, reason: 'the watched stream was closed for good');
  });

  test('B-06 close() ends although a source never finishes cancel', () async {
    final stream = StreamTrooper<int, ()>(
      namespace: 'ticker',
      streamFactory: (_, _) async* {
        await Completer<void>().future;
        yield 1;
      },
    );
    final cubit = _AccessorTubit(stream);
    await settle();
    await cubit.close().timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {},
    );
    expect(cubit.isClosed, isTrue);
  });

  test('B-07 an invalidated, still watched query loads again', () async {
    var fetches = 0;
    final q = QueryTrooper<int, ()>(
      namespace: 'orders',
      fetch: (_) async => ++fetches,
    );
    final cubit = _AccessorTubit(q, eager: true);
    await settle();
    expect(cubit.state, 1);
    q.invalidate(); // what invalidateOnSuccess does after a mutation
    await settle();
    final state = cubit.state;
    await cubit.close();
    await q.dispose();
    expect(state, 2, reason: 'the screen stays on the loading state');
  });

  test('B-08 a run keeps its snapshot after an await', () async {
    final source = counter();
    final cubit = _AsyncTubit(source);
    await settle(); // run 1 waits at its await with the value 0
    source.set(1, ());
    await settle(); // run 2 starts and locks the shared handle again
    cubit.gates.first.complete();
    await settle();
    final seenByRun1 = cubit.readings.single;
    cubit.gates.last.complete();
    await settle();
    await cubit.close();
    await source.dispose();
    expect(seenByRun1, 0);
  });

  test('B-09 no state is emitted once close() was called', () async {
    final a = counter();
    final b = counter();
    final cubit = _PairTubit(a, b);
    await settle();
    final states = <int>[];
    final sub = cubit.stream.listen(states.add);
    final closing = cubit.close();
    b.set(9, ());
    await closing;
    await settle();
    await sub.cancel();
    await a.dispose();
    await b.dispose();
    expect(states, isEmpty);
  });

  test('B-10 a Tloc does not let an old derivation win', () async {
    final source = counter();
    final bloc = _CounterTloc(source);
    await settle();
    final states = <int>[];
    final sub = bloc.stream.listen(states.add);
    for (var i = 1; i <= 200; i++) {
      source.set(i, ());
      if (i.isEven) await null;
    }
    await settle();
    await sub.cancel();
    await bloc.close();
    await source.dispose();
    expect(states.last, 200);
    expect(states, orderedEquals([...states]..sort()));
  });

  testWidgets('B-11 the effect listener follows a new provided bloc', (
    tester,
  ) async {
    final source = counter();
    final first = _EffectTubit(source);
    final second = _EffectTubit(source);
    final seen = <String>[];
    Widget app(_EffectTubit bloc) => BlocProvider<_EffectTubit>.value(
      value: bloc,
      child: TlocEffectListener<_EffectTubit, String>(
        onEffect: (_, effect) => seen.add(effect),
        child: const SizedBox(),
      ),
    );
    await tester.pumpWidget(app(first));
    await tester.pumpWidget(app(second));
    second.say('hello');
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await first.reallyClose();
      await second.reallyClose();
      await source.dispose();
    });
    expect(seen, ['hello']);
  });

  test('B-12 reading effects after close() opens no new controller', () async {
    final source = counter();
    final cubit = _EffectTubit(source);
    await settle();
    await cubit.close();
    var done = false;
    final sub = cubit.effects.listen((_) {}, onDone: () => done = true);
    await settle();
    await sub.cancel();
    await cubit.reallyClose();
    await source.dispose();
    expect(done, isTrue);
  });
}

abstract class _Base extends Tubit<int> {
  _Base() : super(-1);

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<int> emit) =>
      emit(-2);

  @override
  void onAnyLoading(Emit<int> emit) => emit(-1);
}

class _AccessorTubit extends _Base {
  _AccessorTubit(this.accessor, {this.eager = false});
  final Accessor<int, ()> accessor;
  final bool eager;
  late final Watched<int> value = watch(accessor, eager: eager);
  int derivations = 0;

  @override
  List<Watched<Object?>> get sources => [value];

  @override
  FutureOr<MatchResult> matchSources(Emit<int> emit) {
    derivations++;
    if (value.state case DataLoaded(:final data)) {
      emit(data);
      return MatchResult.handled;
    }
    return MatchResult.unhandled;
  }
}

class _IntTubit extends _AccessorTubit {
  _IntTubit(super.accessor);
}

class _EffectTubit extends _AccessorTubit with Effects<String> {
  _EffectTubit(super.accessor);
  void say(String text) => emitEffect(text);

  /// Releases what close() leaves open, so the test itself does not leak.
  Future<void> reallyClose() async {
    await disposeSources();
    await close();
  }
}

class _PairTubit extends _Base {
  _PairTubit(this.a, this.b);
  final Accessor<int, ()> a;
  final Accessor<int, ()> b;
  late final Watched<int> first = watch(a);
  late final Watched<int> second = watch(b);

  @override
  List<Watched<Object?>> get sources => [first, second];

  @override
  FutureOr<MatchResult> matchSources(Emit<int> emit) {
    emit((first.dataOrNull ?? 0) + (second.dataOrNull ?? 0));
    return MatchResult.handled;
  }
}

class _AsyncTubit extends _Base {
  _AsyncTubit(this.accessor);
  final Accessor<int, ()> accessor;
  late final Watched<int> value = watch(accessor);
  final List<Completer<void>> gates = [];
  final List<int?> readings = []; // read after the await

  @override
  List<Watched<Object?>> get sources => [value];

  @override
  Future<MatchResult> matchSources(Emit<int> emit) async {
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    readings.add(value.dataOrNull);
    return MatchResult.handled;
  }
}

sealed class _CounterEvent extends TlocEvent {
  const _CounterEvent();
}

class _CounterTloc extends Tloc<_CounterEvent, int> {
  _CounterTloc(this.accessor) : super(-1);
  final Accessor<int, ()> accessor;
  late final Watched<int> value = watch(accessor);

  @override
  List<Watched<Object?>> get sources => [value];

  @override
  FutureOr<MatchResult> matchSources(Emit<int> emit) {
    emit(value.dataOrNull ?? -1);
    return MatchResult.handled;
  }

  @override
  void handlers() {}

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<int> emit) {}

  @override
  void onAnyLoading(Emit<int> emit) {}
}
