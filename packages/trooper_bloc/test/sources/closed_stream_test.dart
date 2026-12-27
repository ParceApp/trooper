import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../helpers/text_blocs.dart';

void main() {
  group('a source whose data is thrown away', () {
    late KeyedQueryTrooper<int, String, ()> users;
    var version = 0;

    setUp(() {
      version = 0;
      users = KeyedQueryTrooper<int, String, ()>(
        namespace: 'users',
        fetch: (key, _) async => 'user$key-${++version}',
      );
    });

    test('follows its key after it was removed', () async {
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

    test('follows its key after clearAll', () async {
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

    test('follows its key when it is removed during a pause', () async {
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
  });
}
