import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import 'helpers/text_blocs.dart';

class _EffectTloc extends TextTloc with Effects<String> {
  _EffectTloc(super.accessors);
  void send(String effect) => emitEffect(effect);
}

class _EffectTubit extends TextTubit with Effects<String> {
  _EffectTubit(super.accessors);
  void send(String effect) => emitEffect(effect);
}

class _EffectCubit extends Cubit<int> with Effects<String> {
  _EffectCubit() : super(0);
  void send(String effect) => emitEffect(effect);
}

void main() {
  group('closing a bloc with Effects', () {
    test('closes the Tloc itself and stops watching its sources', () async {
      final source = FakeAccessor<String, ()>(initialData: 'v1');
      final tloc = _EffectTloc([source]);
      await pumpEventQueue();

      await tloc.close();

      expect(tloc.isClosed, isTrue);
      source.emitData('v2');
      await pumpEventQueue();
      expect(tloc.state, 'v1');
    });

    test('closes the Tubit itself and stops watching its sources', () async {
      final source = FakeAccessor<String, ()>(initialData: 'v1');
      final tubit = _EffectTubit([source]);
      await pumpEventQueue();

      await tubit.close();

      expect(tubit.isClosed, isTrue);
      source.emitData('v2');
      await pumpEventQueue();
      expect(tubit.state, 'v1');
    });

    test('closes a plain Cubit', () async {
      final cubit = _EffectCubit();
      await cubit.close();
      expect(cubit.isClosed, isTrue);
    });

    test('ends the effects stream', () async {
      final cubit = _EffectCubit();
      final done = expectLater(cubit.effects, emitsInOrder(['a', emitsDone]));
      cubit.send('a');
      await cubit.close();
      await done;
    });

    test('an effect sent while closing is ignored', () async {
      final cubit = _EffectCubit();
      final received = <String>[];
      cubit.effects.listen(received.add);

      final closing = cubit.close();
      cubit.send('late');
      await closing;
      cubit.send('later');
      await pumpEventQueue();

      expect(received, isEmpty);
    });

    test('effects listened to after close ends immediately', () async {
      final cubit = _EffectCubit();
      await cubit.close();
      await expectLater(cubit.effects, emitsDone);
    });

    test('a paused effects listener does not block close', () async {
      final cubit = _EffectCubit();
      final sub = cubit.effects.listen((_) {})..pause();
      await cubit.close().timeout(const Duration(seconds: 1));
      await sub.cancel();
    });
  });
}
