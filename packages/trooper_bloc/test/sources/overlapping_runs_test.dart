import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../helpers/text_blocs.dart';

void main() {
  /// Suspends every run until the test completes its gate, and records what
  /// the source showed before and after the gap.
  (Derive, List<Completer<void>>, Map<int, (String?, String?)>) gated() {
    final gates = <Completer<void>>[];
    final reads = <int, (String?, String?)>{};
    Future<MatchResult> derive(
      List<Watched<String>> sources,
      Emit<String> emit,
    ) async {
      final run = gates.length;
      final gate = Completer<void>();
      gates.add(gate);
      final before = sources.first.dataOrNull;
      await gate.future;
      reads[run] = (before, sources.first.dataOrNull);
      emit('$before');
      return .handled;
    }

    return (derive, gates, reads);
  }

  test('an outdated run keeps its own snapshot', () async {
    final source = FakeAccessor<String, ()>(initialData: 'v1');
    final (derive, gates, reads) = gated();
    final tubit = TextTubit([source], derive: derive);
    await pumpEventQueue();
    source.emitData('v2');
    await pumpEventQueue();
    expect(gates, hasLength(2));

    gates[0].complete();
    await pumpEventQueue();
    expect(reads[0], ('v1', 'v1'));

    gates[1].complete();
    await pumpEventQueue();
    expect(tubit.state, 'v2');
    await tubit.close();
  });

  test('finishing an outdated run does not unlock the current one', () async {
    final source = FakeAccessor<String, ()>(initialData: 'v1');
    final (derive, gates, reads) = gated();
    final tubit = TextTubit([source], derive: derive);
    await pumpEventQueue();
    source.emitData('v2');
    await pumpEventQueue();

    gates[0].complete();
    await pumpEventQueue();
    source.emitData('v3');
    await pumpEventQueue();
    gates[1].complete();
    await pumpEventQueue();
    expect(reads[1], ('v2', 'v2'));

    gates[2].complete();
    await pumpEventQueue();
    expect(tubit.state, 'v3');
    await tubit.close();
  });

  test('code outside matchSources reads the live state', () async {
    final source = FakeAccessor<String, ()>(initialData: 'v1');
    final (derive, gates, _) = gated();
    final tubit = TextTubit([source], derive: derive);
    await pumpEventQueue();
    tubit.watched; // the run is suspended with v1
    source.emitData('v2');
    await Future<void>.delayed(Duration.zero);

    expect(tubit.watched.single.dataOrNull, 'v2');
    for (final gate in gates) {
      gate.complete();
    }
    await tubit.close();
  });
}
