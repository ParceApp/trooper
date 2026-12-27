// A mutation may await another mutation of the same queue, for example
// "checkout" that first saves the address. It must never wait for itself.
//
// Not covered, because no queue can solve it: a on queue 1 awaits b on queue 2
// while b awaits a mutation on queue 1.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  late TrooperMutationQueue queue;
  late List<String> log;

  setUp(() {
    queue = TrooperMutationQueue();
    log = [];
  });

  TrooperMutation<String, ()> mutation(
    String name, {
    Future<void> Function()? body,
    TrooperMutationQueue? on,
  }) => TrooperMutation(
    namespace: name,
    queue: on ?? queue,
    action: (_) async {
      log.add('+$name');
      await body?.call();
      await Future<void>.delayed(const Duration(milliseconds: 2));
      log.add('-$name');
      return name;
    },
  );

  Future<T> soon<T>(Future<T> future) =>
      future.timeout(const Duration(seconds: 2));

  test('M-06 nested mutations run in order, before queued ones', () async {
    final first = mutation('first');
    final second = mutation('second');
    final other = mutation('other');
    final outer = mutation(
      'outer',
      body: () => Future.wait([first(()), second(())]),
    );
    await soon(Future.wait([outer(()), other(())]));
    expect(log, [
      '+outer',
      '+first',
      '-first',
      '+second',
      '-second',
      '-outer',
      '+other',
      '-other',
    ]);
  });

  test('M-07 nesting works through a second queue and back', () async {
    final inner = mutation('inner');
    final middle = mutation(
      'middle',
      on: TrooperMutationQueue(),
      body: () => inner(()),
    );
    final outer = mutation('outer', body: () => middle(()));
    await soon(outer(()));
    expect(log.first, '+outer');
    expect(log.last, '-outer');
    expect(log, hasLength(6));
  });

  test('M-08 a failing nested mutation frees the queue', () async {
    final failing = mutation(
      'failing',
      body: () async => throw StateError('no network'),
    );
    final outer = mutation('outer', body: () => failing(()));
    final after = mutation('after');
    final result = await soon(
      outer(()).then<Object>((v) => v, onError: (Object e) => e),
    );
    await soon(after(()));
    expect(result, isNot('outer'));
    expect(log.last, '-after');
  });

  test('M-09 dispose during a nested mutation ends', () async {
    final gate = Completer<void>();
    final inner = mutation('inner', body: () => gate.future);
    final outer = mutation('outer', body: () => inner(()));
    final result = outer(()).then<Object>((v) => v, onError: (Object e) => e);
    await settle();
    final disposed = queue.dispose();
    gate.complete();
    await soon(disposed);
    await soon(result);
  });

  test('M-10 a callback that outlives its mutation queues normally', () async {
    final later = mutation('later');
    final source = StreamController<void>.broadcast();
    late StreamSubscription<void> sub;
    Future<void>? run;
    final setUpListener = mutation(
      'setup',
      body: () async => sub = source.stream.listen((_) => run = later(())),
    );
    await soon(setUpListener(()));
    final gate = Completer<void>();
    final running = mutation('running', body: () => gate.future)(());
    await settle();
    source.add(null);
    await settle();
    expect(log.last, '+running');
    gate.complete();
    await soon(running);
    await soon(run!);
    expect(log.last, '-later');
    await sub.cancel();
    await source.close();
  });
}
