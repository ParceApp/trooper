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

    test('loads with the parameter bound by withParams()', () async {
      final search = searchQuery();
      final tubit = TextTubit([search.withParams((text: 'dart'))]);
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

  test('a bloc can follow another entry that is already loaded', () async {
    final users = KeyedQueryTrooper<int, String, ()>(
      namespace: 'users',
      fetch: (id, _) async => 'user$id',
    );
    await users[2].get(());
    final tubit = _SelectingTubit(users);
    await pumpEventQueue();
    final states = <String>[tubit.state];
    tubit.stream.listen(states.add);

    tubit.select(2);
    await pumpEventQueue();
    expect(states, ['user1', 'user2']);

    users.setKey(1, 'renamed', ());
    await pumpEventQueue();
    expect(states, ['user1', 'user2']);
    await tubit.close();
    await users.dispose();
  });

  group('invalidate', () {
    test('a mutation reloads what is on screen without a spinner', () async {
      var version = 0;
      final names = QueryTrooper<String, ()>(
        namespace: 'names',
        fetch: (_) async => 'v${++version}',
      );
      final rename = TrooperMutation<String, ()>(
        namespace: 'rename',
        action: (_) async => 'done',
        invalidateOnSuccess: [names],
      );
      final tloc = TextTloc([names]);
      await pumpEventQueue();
      final states = <String>[];
      tloc.stream.listen(states.add);

      await rename.execute(());
      await pumpEventQueue();

      expect(states, ['v2']);
      await tloc.close();
      await rename.dispose();
      await names.dispose();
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
}

class _SelectingTubit extends Tubit<String> {
  _SelectingTubit(this.users) : super('init');

  final KeyedQueryTrooper<int, String, ()> users;
  late var user = watch(users[1]);

  @override
  List<Watched<Object?>> get sources => [user];

  void select(int id) {
    unwatch(user);
    user = watch(users[id]);
  }

  @override
  MatchResult matchSources(Emit<String> emit) => joinLoaded([user], emit);

  @override
  void onAnyLoading(Emit<String> emit) => emit('loading');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      emit('error: $error');
}
