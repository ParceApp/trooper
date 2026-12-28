import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 15));

/// What a screen sees, without the first state.
Future<List<StatefulData<T>>> statesOf<T>(
  Stream<StatefulData<T>> stream,
  Future<void> Function() action,
) async {
  final states = <StatefulData<T>>[];
  final subscription = stream.listen(states.add);
  await settle();
  states.clear();
  await action();
  await settle();
  await subscription.cancel();
  return states;
}

void main() {
  group('noCache() keeps visible data', () {
    late bool isOffline;
    late QueryTrooper<int, ({int page})> query;

    setUp(() async {
      isOffline = false;
      query = QueryTrooper(
        namespace: 'page',
        config: const TrooperConfig.noCache(),
        fetch: (p) async => isOffline ? throw StateError('offline') : p.page,
      );
      await query.get((page: 1));
    });

    tearDown(() => query.dispose());

    for (final (name, reload) in [
      ('get()', (QueryTrooper<int, ({int page})> q) => q.get((page: 1))),
      (
        'refresh()',
        (QueryTrooper<int, ({int page})> q) => q.refresh((page: 1)),
      ),
    ]) {
      test('while $name loads and after it failed', () async {
        isOffline = true;
        final states = await statesOf(
          query.stream,
          () => reload(query).then<void>((_) {}, onError: (_) {}),
        );
        expect(states, [
          isA<DataRefreshing<int>>().having((s) => s.data, 'data', 1),
          isA<DataError<int>>().having((s) => s.staleData, 'staleData', 1),
        ]);
      });
    }

    test('but not for another parameter', () async {
      isOffline = true;
      final states = await statesOf(
        query.stream,
        () => query.get((page: 2)).then<void>((_) {}, onError: (_) {}),
      );
      expect(states, [
        isA<DataLoading<int>>(),
        isA<DataError<int>>().having((s) => s.staleData, 'staleData', isNull),
      ]);
    });
  });

  group('null is data', () {
    for (final (name, config) in [
      ('with a cache', const TrooperConfig()),
      ('without a cache', const TrooperConfig.noCache()),
    ]) {
      test('a query $name refreshes it instead of loading', () async {
        final query = QueryTrooper<int?, ()>(
          namespace: 'user',
          config: config,
          fetch: (_) async => null,
        );
        await query.get(());
        for (final reload in [
          () async => query.refresh(()),
          () async => query.invalidate(),
        ]) {
          final states = await statesOf(query.stream, reload);
          expect(states, [
            isA<DataRefreshing<int?>>(),
            isA<DataLoaded<int?>>(),
          ]);
        }
        await query.dispose();
      });
    }

    test('a stream keeps it while it reconnects', () async {
      final source = StreamController<int?>.broadcast();
      final stream = StreamTrooper<int?, ()>(
        namespace: 'user',
        streamFactory: (_, _) => source.stream,
        keepAlive: true,
      );
      await stream.connect(());
      source.add(null);
      await settle();
      await stream.disconnect();
      await stream.connect(());
      expect(stream.current(), isA<DataRefreshing<int?>>());
      await stream.dispose();
      await source.close();
    });
  });
}
