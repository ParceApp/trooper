import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';

import '../helpers/text_blocs.dart';

void main() {
  group('pause and resume', () {
    late FakeAccessor<String, ()> source;
    late TextTubit tubit;

    setUp(() async {
      source = FakeAccessor<String, ()>(initialData: 'v1');
      tubit = TextTubit([source]);
      await pumpEventQueue();
    });

    tearDown(() => tubit.close());

    test('one resume is enough after pausing twice', () async {
      tubit
        ..pause()
        ..pause()
        ..resume();
      await pumpEventQueue();

      source.emitData('v2');
      await pumpEventQueue();

      expect(tubit.state, 'v2');
    });

    test('resume shows the latest state, not the missed ones', () async {
      final emitted = <String>[];
      final sub = tubit.stream.listen(emitted.add);

      tubit.pause();
      source.emitData('v2');
      source.emitData('v3');
      source.emitData('v4');
      await pumpEventQueue();
      tubit.resume();
      await pumpEventQueue();

      expect(emitted, ['v4']);
      await sub.cancel();
    });

    test('watched state stays as it was while paused', () async {
      tubit.pause();
      source.emitData('v2');
      await pumpEventQueue();
      expect(tubit.watched.single.dataOrNull, 'v1');

      tubit.resume();
      expect(tubit.watched.single.dataOrNull, 'v2');
    });

    test('a source watched while paused starts paused', () async {
      final other = FakeAccessor<String, ()>(initialData: 'o1');
      var derivations = 0;
      final paused = TextTubit(
        [source],
        derive: (sources, emit) {
          derivations++;
          return joinLoaded(sources, emit);
        },
      );
      await pumpEventQueue();
      paused.pause();
      final late = paused.watch(other);
      await pumpEventQueue();
      derivations = 0;

      other.emitData('o2');
      await pumpEventQueue();
      expect(derivations, 0);
      expect(late.dataOrNull, 'o1');

      paused.resume();
      expect(late.dataOrNull, 'o2');
      await paused.close();
    });
  });
}
