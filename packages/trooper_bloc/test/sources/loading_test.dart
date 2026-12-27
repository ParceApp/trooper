import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../helpers/text_blocs.dart';

/// Tubit that only listens to [accessor].
class _ObservingTubit extends TextTubit {
  _ObservingTubit(this.accessor) : super(const []);
  final Accessor<String, Parameter> accessor;
  late final Watched<String> _observed = observe(accessor);

  @override
  List<Watched<String>> get watched => [_observed];
}

void main() {
  late List<String> requests;

  setUp(() => requests = []);

  QueryTrooper<String, ({String text})> searchQuery() => QueryTrooper(
    namespace: 'search',
    fetch: (p) async {
      requests.add(p.text);
      return 'result for ${p.text}';
    },
  );

  group('watch', () {
    test('loads a source that has no data yet', () async {
      final query = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'Ada',
      );
      final tubit = TextTubit([query]);
      await pumpEventQueue();
      expect(tubit.state, 'Ada');
      await tubit.close();
      await query.dispose();
    });

    test('loads once for several blocs and uses fresh data', () async {
      var fetches = 0;
      final query = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => 'fetch ${++fetches}',
      );
      final first = [
        TextTubit([query]),
        TextTubit([query]),
      ];
      await pumpEventQueue();
      final late = TextTubit([query]);
      await pumpEventQueue();

      expect(late.state, 'fetch 1');
      expect(fetches, 1);
      for (final tubit in [...first, late]) {
        await tubit.close();
      }
      await query.dispose();
    });

    test('loads a key of a keyed trooper', () async {
      final users = KeyedQueryTrooper<int, String, ()>(
        namespace: 'users',
        fetch: (key, _) async => 'user $key',
      );
      final tubit = TextTubit([users[7]]);
      await pumpEventQueue();
      expect(tubit.state, 'user 7');
      await tubit.close();
      await users.dispose();
    });

    test('loads with the parameter bound by at()', () async {
      final search = searchQuery();
      final tubit = TextTubit([search.at((text: 'dart'))]);
      await pumpEventQueue();
      expect(tubit.state, 'result for dart');
      expect(requests, ['dart']);
      await tubit.close();
      await search.dispose();
    });

    test('shows a failed load through onAnyError and tries again for the next '
        'bloc', () async {
      var fetches = 0;
      final query = QueryTrooper<String, ()>(
        namespace: 'user',
        fetch: (_) async => ++fetches == 1 ? throw 'offline' : 'Ada',
      );
      final first = TextTubit([query]);
      await pumpEventQueue();
      expect(first.state, startsWith('error: '));
      expect(first.errors, isEmpty);
      await first.close();

      final second = TextTubit([query]);
      await pumpEventQueue();
      expect(second.state, 'Ada');
      await second.close();
      await query.dispose();
    });
  });

  group('observe', () {
    test('never loads, but shows what others load', () async {
      final search = searchQuery();
      final tubit = _ObservingTubit(search);
      await pumpEventQueue();
      expect(requests, isEmpty);
      expect(tubit.state, 'loading');

      search.trigger((text: 'dart'));
      await pumpEventQueue();
      expect(tubit.state, 'result for dart');
      await tubit.close();
      await search.dispose();
    });

    test('does not connect a stream', () async {
      var connections = 0;
      final ticker = StreamTrooper<String, ()>(
        namespace: 'ticker',
        streamFactory: (_, _) {
          connections++;
          return Stream.value('tick');
        },
      );
      final observing = _ObservingTubit(ticker);
      await pumpEventQueue();
      expect(connections, 0);

      final watching = TextTubit([ticker]);
      await pumpEventQueue();
      expect(connections, 1);
      expect(observing.state, 'tick');
      await observing.close();
      await watching.close();
      await ticker.dispose();
    });
  });

  group('an accessor bound with at()', () {
    test('passes its parameter to every request', () async {
      final search = searchQuery();
      final dart = search.at((text: 'dart'));

      expect(await dart.get(()), 'result for dart');
      expect(await dart.refresh(()), 'result for dart');
      dart.trigger((), forceRefresh: true);
      await pumpEventQueue();
      expect(requests, ['dart', 'dart', 'dart']);

      expect(dart.currentData(), 'result for dart');
      expect(dart.current(), search.current());
      expect(dart.stream.currentData, 'result for dart');

      dart.invalidate();
      expect(search.current(), const DataInitial<String>());
      await search.dispose();
    });

    test('equals another one with the same accessor and parameter', () {
      final search = searchQuery();
      expect(search.at((text: 'a')), search.at((text: 'a')));
      expect(search.at((text: 'a')).hashCode, search.at((text: 'a')).hashCode);
      expect(search.at((text: 'a')), isNot(search.at((text: 'b'))));
    });
  });
}
