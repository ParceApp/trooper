import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../helpers/text_blocs.dart';

void main() {
  group('a source stream that ends', () {
    late KeyedQueryTrooper<int, String, ()> users;
    var version = 0;

    setUp(() {
      version = 0;
      users = KeyedQueryTrooper<int, String, ()>(
        namespace: 'users',
        fetch: (key, _) async => 'user$key-${++version}',
      );
    });

    test('is watched again after its key was removed', () async {
      await users[1].get(());
      final tubit = TextTubit([users[1]]);
      await pumpEventQueue();
      expect(tubit.state, 'user1-1');

      await users.removeKey(1);
      await pumpEventQueue();
      expect(tubit.state, 'loading');

      await users[1].get(());
      await pumpEventQueue();
      expect(tubit.state, 'user1-2');

      await tubit.close();
      await users.dispose();
    });

    test('is watched again after clearAll', () async {
      await users[1].get(());
      final tubit = TextTubit([users[1]]);
      await pumpEventQueue();

      await users.clearAll();
      await users[1].get(());
      await pumpEventQueue();

      expect(tubit.state, 'user1-2');
      await tubit.close();
      await users.dispose();
    });

    test('is watched again when its key is removed during a pause', () async {
      await users[1].get(());
      final tubit = TextTubit([users[1]]);
      await pumpEventQueue();

      tubit.pause();
      await users.removeKey(1);
      await pumpEventQueue();
      expect(tubit.watched.single.dataOrNull, 'user1-1');

      tubit.resume();
      await users[1].get(());
      await pumpEventQueue();
      expect(tubit.state, 'user1-2');
      await tubit.close();
      await users.dispose();
    });

    test('keeps the last state when the trooper is disposed', () async {
      final query = QueryTrooper<String, ()>(
        namespace: 'q',
        fetch: (_) async => 'data',
      );
      await query.get(());
      final tubit = TextTubit([query]);
      await pumpEventQueue();

      await query.dispose();
      await pumpEventQueue();

      expect(tubit.state, 'data');
      expect(tubit.errors, isEmpty);
      await tubit.close();
    });

    test('is given up when every new stream ends as well', () async {
      final source = FakeAccessor<String, ()>(initialData: 'v1');
      final ended = _EndedAccessor();
      final tubit = TextTubit([source, ended]);
      await pumpEventQueue();

      expect(ended.watchCount, lessThan(10));
      source.emitData('v2');
      await pumpEventQueue();
      expect(tubit.state, 'v2+ended');
      await tubit.close();
    });
  });
}

/// Accessor whose streams always end right away.
final class _EndedAccessor implements Accessor<String, ()> {
  int watchCount = 0;

  @override
  StatefulStream<String> get stream =>
      StatefulStream(const Stream.empty(), currentStateProvider: current);

  @override
  StatefulStream<String> watch({()? initialParameter, bool eager = false}) {
    watchCount++;
    return stream;
  }

  @override
  StatefulData<String> current() => const DataLoaded('ended');

  @override
  String? currentData() => 'ended';

  @override
  Future<String> get(() parameter, {bool forceRefresh = false}) async =>
      'ended';

  @override
  Future<String> refresh(() parameter) async => 'ended';

  @override
  void trigger(() parameter, {bool forceRefresh = false}) {}

  @override
  void invalidate() {}
}
