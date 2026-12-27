import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

void main() {
  test('watch() in the run of another bloc updates its own', () async {
    final user = FakeAccessor<String, ()>(initialData: 'Ada');
    final details = FakeAccessor<String, ()>(initialData: 'details');
    final child = _SlotTubit((_) => []);
    await pumpEventQueue();
    final parent = _SlotTubit(
      (t) => [t.watch(user)],
      onRun: () async => child.show(details),
    );
    await pumpEventQueue();
    final state = child.state;
    await parent.close();
    await child.close();
    expect(state, 'details');
  });

  test('an outdated run drops no effects of another bloc', () async {
    final user = FakeAccessor<String, ()>(initialData: 'Ada');
    final gate = Completer<void>();
    final other = _SlotTubit((_) => []);
    final effects = <String>[];
    other.effects.listen(effects.add);
    var runs = 0;
    final tubit = _SlotTubit(
      (t) => [t.watch(user)],
      onRun: () async {
        if (++runs > 1) return;
        await gate.future;
        other.send('saved');
      },
    );
    await pumpEventQueue();
    user.emitData('Bob');
    await pumpEventQueue();
    gate.complete();
    await pumpEventQueue();
    await tubit.close();
    await other.close();
    expect(effects, ['saved']);
  });

  test('a run does not freeze the sources of another bloc', () async {
    final user = FakeAccessor<String, ()>(initialData: 'Ada');
    final count = FakeAccessor<String, ()>(initialData: '1');
    final other = _SlotTubit((t) => [t.watch(count)]);
    final reads = <String?>[];
    final tubit = _SlotTubit(
      (t) => [t.watch(user)],
      onRun: () async {
        reads.add(other.slots.single.dataOrNull);
        count.emitData('2');
        reads.add(other.slots.single.dataOrNull);
      },
    );
    await pumpEventQueue();
    await tubit.close();
    await other.close();
    expect(reads, ['1', '2']);
  });

  test('a stream error does not hide newer data', () async {
    final source = FakeAccessor<String, ()>(initialData: '1');
    final tubit = _SlotTubit((t) => [t.watch(source)]);
    await pumpEventQueue();
    source.emitStreamError('offline');
    await pumpEventQueue();
    source.emitData('2');
    final seen = tubit.slots.single.dataOrNull;
    final isError = tubit.slots.single.isError;
    await tubit.close();
    expect((seen, isError), ('2', false));
  });

  test('random operations end in the state of the sources', () async {
    for (var seed = 0; seed < 4000; seed++) {
      await _runModel(Random(seed), reason: 'seed $seed');
    }
  });
}

/// Applies random operations to two exchangeable sources of a [_SlotTubit] and
/// compares its final state with that of the sources.
Future<void> _runModel(Random random, {required String reason}) async {
  final accessors = [for (var i = 0; i < 3; i++) FakeAccessor<String, ()>()];
  final gates = <Completer<void>>[];
  final watched = <Watched<String>, FakeAccessor<String, ()>>{};
  final streamErrors = <Watched<String>, String>{};
  void openGate() => gates.removeAt(random.nextInt(gates.length)).complete();

  Watched<String> open(_SlotTubit tubit) {
    final accessor = accessors[random.nextInt(3)];
    final source = random.nextBool()
        ? tubit.watch(accessor)
        : tubit.observe(accessor);
    watched[source] = accessor;
    return source;
  }

  final tubit = _SlotTubit(
    (t) => [open(t), open(t)],
    onRun: () async {
      if (random.nextBool()) return;
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    },
  );
  for (var i = 0; i < 25; i++) {
    final accessor = accessors[random.nextInt(3)];
    void forgetStreamError() =>
        streamErrors.removeWhere((source, _) => watched[source] == accessor);
    switch (random.nextInt(11)) {
      case 0 || 1:
        accessor.emitData('$i');
        forgetStreamError();
      case 2:
        accessor.emitError('e$i');
        forgetStreamError();
      case 3:
        accessor.emitStreamError('s$i');
        for (final source in tubit.slots) {
          if (watched[source] == accessor) streamErrors[source] = 's$i';
        }
      case 4 || 5:
        final slot = random.nextInt(2);
        final old = tubit.slots[slot];
        streamErrors.remove(old);
        if (random.nextBool()) tubit.unwatch(old);
        tubit.slots = [...tubit.slots]..[slot] = open(tubit);
        tubit.unwatch(old);
      case 6:
        tubit.pause();
      case 7:
        tubit.resume();
      case 8:
        tubit.rederive();
      case 9 when gates.isNotEmpty:
        openGate();
      default:
        await (random.nextBool() ? null : Future<void>.delayed(Duration.zero));
    }
  }
  tubit.resume();
  do {
    while (gates.isNotEmpty) {
      openGate();
    }
    await pumpEventQueue(times: 2);
  } while (gates.isNotEmpty);

  final states = [
    for (final source in tubit.slots)
      if (streamErrors[source] case final error?)
        DataError<String>(error)
      else
        watched[source]!.current(),
  ];
  final expected = states.every((state) => state.isLoaded)
      ? {states.map((state) => state.dataOrNull).join('+')}
      : states.any((state) => state.isError)
      ? {
          for (final state in states)
            if (state.isError) 'error: ${state.errorOrNull}',
        }
      : {'loading'};
  expect(expected, contains(tubit.state), reason: reason);
  await tubit.close();
  expect(accessors.any((a) => a.hasListeners), isFalse, reason: reason);
}

/// Tubit that shows the data of exchangeable sources joined by `+`.
class _SlotTubit extends Tubit<String> with Effects<String> {
  _SlotTubit(this.open, {this.onRun}) : super('init');

  final List<Watched<String>> Function(_SlotTubit tubit) open;
  final Future<void> Function()? onRun;
  late List<Watched<String>> slots = open(this);

  void show(Accessor<String, ()> accessor) => slots = [watch(accessor)];

  void send(String effect) => emitEffect(effect);

  @override
  List<Watched<Object?>> get sources => slots;

  @override
  Future<MatchResult> matchSources(Emit<String> emit) async {
    final slots = this.slots;
    await onRun?.call();
    if (!slots.every((slot) => slot.hasData)) return .unhandled;
    emit(slots.map((slot) => slot.dataOrNull).join('+'));
    return .handled;
  }

  @override
  void onAnyLoading(Emit<String> emit) => emit('loading');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      emit('error: $error');
}
