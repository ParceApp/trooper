import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import 'helpers/text_blocs.dart';

class _FailingReporter extends TextTubit {
  _FailingReporter() : super([], derive: (_, _) => throw 'broken matchSources');

  @override
  void onError(Object error, StackTrace stackTrace) {
    super.onError(error, stackTrace);
    throw 'broken onError';
  }
}

/// Runs [body] and returns every error nobody caught.
Future<List<Object>> uncaughtErrors(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(() async {
    await body();
    done.complete();
  }, (error, _) => errors.add(error));
  await done.future;
  return errors;
}

void main() {
  group('failing fallbacks', () {
    test('an exception in onAnyError is reported once, not uncaught', () async {
      late TextTubit tubit;
      var calls = 0;
      final uncaught = await uncaughtErrors(() async {
        final source = FakeAccessor<String, ()>()..emitError('offline');
        tubit = TextTubit(
          [source],
          failure: (error, emit) {
            calls++;
            throw 'broken onAnyError';
          },
        );
        await pumpEventQueue();
        await tubit.close();
      });

      expect(uncaught, isEmpty);
      expect(calls, 1);
      expect(tubit.errors, ['broken onAnyError']);
    });

    test(
      'reports both errors when matchSources and onAnyError throw',
      () async {
        late TextTubit tubit;
        final uncaught = await uncaughtErrors(() async {
          tubit = TextTubit(
            [FakeAccessor<String, ()>(initialData: 'v1')],
            derive: (_, _) => throw 'broken matchSources',
            failure: (_, _) => throw 'broken onAnyError',
          );
          await pumpEventQueue();
          await tubit.close();
        });

        expect(uncaught, isEmpty);
        expect(tubit.errors, ['broken matchSources', 'broken onAnyError']);
      },
    );

    test('a failing onError does not keep onAnyError from running', () async {
      late _FailingReporter tubit;
      final uncaught = await uncaughtErrors(() async {
        tubit = _FailingReporter();
        await pumpEventQueue();
        await tubit.close();
      });

      expect(uncaught, ['broken onError']);
      expect(tubit.state, 'error: broken matchSources');
    });

    test('a stream error keeps the data loaded before as staleData', () async {
      final source = FakeAccessor<String, ()>(initialData: 'v1');
      final tubit = TextTubit([source]);
      await pumpEventQueue();

      source.emitStreamError('broken stream');
      await pumpEventQueue();

      expect(tubit.state, 'error: broken stream');
      final state = tubit.watched.single.state;
      expect((state as dynamic).staleData, 'v1');
      await tubit.close();
    });
  });

  group('closing', () {
    test('isClosed is true as soon as close is called', () async {
      final tloc = TextTloc([FakeAccessor<String, ()>()]);
      final tubit = TextTubit([FakeAccessor<String, ()>()]);
      final closing = [tloc.close(), tubit.close()];
      expect(tloc.isClosed, isTrue);
      expect(tubit.isClosed, isTrue);
      await Future.wait(closing);
    });

    test('no derivation runs after close was called', () async {
      final source = FakeAccessor<String, ()>(initialData: 'v1');
      var derivations = 0;
      final tubit = TextTubit(
        [source, FakeAccessor<String, ()>(initialData: 'x')],
        derive: (sources, emit) {
          derivations++;
          return joinLoaded(sources, emit);
        },
      );
      await pumpEventQueue();
      derivations = 0;

      tubit.rederive();
      final closing = tubit.close();
      await closing;
      await pumpEventQueue();

      expect(derivations, 0);
    });

    test('Tubit.emit after close is ignored like Tloc.emit', () async {
      final tloc = TextTloc([], derive: (_, _) => .handled);
      final tubit = TextTubit([], derive: (_, _) => .handled);
      await tloc.close();
      await tubit.close();

      tloc.emit('late');
      tubit.emit('late');

      expect(tloc.state, 'init');
      expect(tubit.state, 'init');
      expect(tubit.errors, isEmpty);
    });

    test(
      'watch after close returns the current state without listening',
      () async {
        final source = FakeAccessor<String, ()>(initialData: 'v1');
        final tubit = TextTubit([]);
        await tubit.close();

        final late = tubit.watch(source);
        source.emitData('v2');
        await pumpEventQueue();

        expect(late.dataOrNull, 'v1');
        expect(source.watchCount, 0);
      },
    );
  });

  test('close ends although a source never finishes cancelling', () async {
    Stream<String> neverEnds() async* {
      await Completer<void>().future;
      yield 'never';
    }

    final ticker = StreamTrooper<String, ()>(
      namespace: 'ticker',
      streamFactory: (_, _) => neverEnds(),
    );
    final tubit = TextTubit([ticker]);
    await pumpEventQueue();
    await tubit.close().timeout(const Duration(seconds: 1));
    expect(tubit.isClosed, isTrue);
  });

  test('Tloc emits derived states in order under rapid updates', () async {
    final source = LocalTrooper<String, ()>(
      namespace: 'counter',
      initialValue: '0',
    );
    final tloc = TextTloc([source]);
    await pumpEventQueue();
    final emitted = <int>[];
    final sub = tloc.stream.listen((state) => emitted.add(int.parse(state)));

    for (var i = 1; i <= 200; i++) {
      source.set('$i', ());
      if (i.isEven) await null;
    }
    await pumpEventQueue();

    expect(emitted.last, 200);
    expect(emitted, orderedEquals([...emitted]..sort()));
    await sub.cancel();
    await tloc.close();
    await source.dispose();
  });

  testWidgets('a Tubit can be closed inside testWidgets', (tester) async {
    final tubit = TextTubit([FakeAccessor<String, ()>(initialData: 'v1')]);
    await tester.pump();
    await tubit.close();
    expect(tubit.isClosed, isTrue);
  });

  test('a custom Bloc.transformer does not drop derived states', () async {
    final original = Bloc.transformer;
    addTearDown(() => Bloc.transformer = original);
    // Same behavior as `droppable()` from package:bloc_concurrency.
    Bloc.transformer = (events, mapper) {
      var busy = false;
      return events.where((_) => !busy).asyncExpand((event) {
        busy = true;
        return mapper(event).transform(
          StreamTransformer.fromHandlers(
            handleDone: (sink) {
              busy = false;
              sink.close();
            },
          ),
        );
      });
    };

    final tloc = TextTloc(
      [FakeAccessor<String, ()>(initialData: 'v1')],
      derive: (sources, emit) {
        emit('partial');
        emit('complete');
        return .handled;
      },
    );
    await pumpEventQueue();

    expect(tloc.state, 'complete');
    await tloc.close();
  });
}
