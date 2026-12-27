import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

const _short = Duration(milliseconds: 5);

/// The same scenarios for a single and a keyed query.
typedef _Subject = ({
  LifecycleAware trooper,
  Accessor<int, ()> accessor,
  void Function(int value) set,
});

void main() {
  late int loads;
  late bool isOnline;

  setUp(() {
    loads = 0;
    isOnline = true;
  });

  Future<int> fetch() async {
    loads++;
    return isOnline ? loads : throw StateError('offline');
  }

  final subjects = <String, _Subject Function(TrooperConfig)>{
    'QueryTrooper': (config) {
      final q = QueryTrooper<int, ()>(
        namespace: 'q',
        fetch: (_) => fetch(),
        config: config,
      );
      return (trooper: q, accessor: q, set: (value) => q.set(value, ()));
    },
    'KeyedQueryTrooper': (config) {
      final q = KeyedQueryTrooper<int, int, ()>(
        namespace: 'k',
        fetch: (_, _) => fetch(),
        config: config,
      );
      return (
        trooper: q,
        accessor: q[1],
        set: (value) => q.setKey(1, value, ()),
      );
    },
  };

  Future<void> background(_Subject s) async {
    await s.trooper.pause();
    await Future<void>.delayed(_short * 3);
    await s.trooper.resume();
    await pumpEventQueue();
  }

  subjects.forEach((name, build) {
    group(name, () {
      Future<(_Subject, StreamSubscription<Object>)> open({
        TrooperConfig config = const TrooperConfig(timeToLive: _short),
      }) async {
        final s = build(config);
        final screen = s.accessor
            .watch(initialParameter: (), eager: true)
            .listen((_) {});
        await pumpEventQueue();
        return (s, screen);
      }

      test('resume() loads watched outdated data again', () async {
        final (s, screen) = await open();
        await background(s);
        expect(s.accessor.currentData(), 2);
        await screen.cancel();
        await background(s);
        expect(loads, 2, reason: 'nobody watches any more');
        await s.trooper.dispose();
      });

      test('resume() keeps fresh data', () async {
        final (s, screen) = await open(config: const TrooperConfig());
        await background(s);
        expect(loads, 1);
        await screen.cancel();
        await s.trooper.dispose();
      });

      test('resume() repeats no failed request, recover() does', () async {
        isOnline = false;
        final (s, screen) = await open();
        await background(s);
        expect(loads, 1);
        isOnline = true;
        await s.trooper.recover();
        await pumpEventQueue();
        expect(s.accessor.currentData(), 2);
        await screen.cancel();
        await s.trooper.dispose();
      });

      test('resume() keeps a value from set()', () async {
        final (s, screen) = await open();
        s.set(99);
        await background(s);
        expect(s.accessor.currentData(), 99);
        expect(loads, 1);
        await screen.cancel();
        await s.trooper.dispose();
      });

      test('resume() and recover() together send one request', () async {
        final (s, screen) = await open();
        await s.trooper.pause();
        await Future<void>.delayed(_short * 3);
        await s.trooper.resume();
        await s.trooper.recover();
        await pumpEventQueue();
        expect(loads, 2);
        await screen.cancel();
        await s.trooper.dispose();
      });

      test('both can be turned off', () async {
        final (s, screen) = await open(
          config: const TrooperConfig(
            timeToLive: _short,
            refetchOnResume: false,
            refetchOnReconnect: false,
          ),
        );
        await background(s);
        await s.trooper.recover();
        await pumpEventQueue();
        expect(loads, 1);
        await screen.cancel();
        await s.trooper.dispose();
      });
    });
  });
}
