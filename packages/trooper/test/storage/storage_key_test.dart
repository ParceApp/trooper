import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../stress/stress_support.dart';

class _Opaque {
  const _Opaque(this.id);
  final String id;
}

class _Named {
  const _Named(this.id);
  final String id;
  @override
  String toString() => 'Named($id)';
}

/// Like a class of package:equatable in a release build.
class _OnlyType {
  const _OnlyType();
  @override
  String toString() => '$runtimeType';
}

enum _Mode { dark }

void main() {
  group('QueryKey.storageKey', () {
    test('is versioned and URI-encodes each segment', () {
      expect(
        const QueryKey('a:b', (q: 'x:y')).storageKey,
        'trooper:1:a%3Ab:(q%3A%20x%3Ay)',
      );
      expect(
        const QueryKey.keyed('users', parameter: (), key: 'u:1').storageKey,
        'trooper:1:users:():u%3A1',
      );
    });

    test('separates the fields of positional records', () {
      String keyOf(Record parameter) => QueryKey('n', parameter).storageKey;

      expect(keyOf((1, 'a')), 'trooper:1:n:(1,a)');
      expect(keyOf(('a, b', 'c')), isNot(keyOf(('a', 'b, c'))));
      expect(keyOf(('a,b', 'c')), isNot(keyOf(('a', 'b,c'))));
      expect(keyOf((('a, b', 'c'), 1)), isNot(keyOf((('a', 'b, c'), 1))));
      expect(keyOf(('null',)), isNot(keyOf((null,))));
      expect(keyOf(('', null)), isNot(keyOf((null, ''))));
      expect(
        QueryKey.keyed('n', parameter: (), key: ('a, b', 'c')).storageKey,
        isNot(
          QueryKey.keyed('n', parameter: (), key: ('a', 'b, c')).storageKey,
        ),
      );
    });

    test('namespaces sharing a prefix do not share a storage prefix', () {
      final a = const QueryKey('a', ()).storageKey;
      final ab = const QueryKey('a:b', ()).storageKey;
      expect(a.startsWith(QueryKey.storagePrefix('a')), isTrue);
      expect(ab.startsWith(QueryKey.storagePrefix('a')), isFalse);
    });

    test('finds the entries of an entity key that is a record', () {
      const key = QueryKey.keyed('n', parameter: (1, 'a'), key: ('x', 2));

      expect(
        QueryKey.storageKeyMatchesEntity(
          key.storageKey,
          namespace: 'n',
          entityKey: ('x', 2),
        ),
        isTrue,
      );
    });

    test('flags parameters and keys without a stable toString', () {
      expect(const QueryKey('n', (f: _Named('A'))).hasStableStorageKey, isTrue);
      expect(
        const QueryKey('n', (f: _Opaque('A'))).hasStableStorageKey,
        isFalse,
      );
      expect(
        const QueryKey.keyed(
          'n',
          parameter: (),
          key: _Opaque('A'),
        ).hasStableStorageKey,
        isFalse,
      );
    });

    test('flags a toString that shows only the class name', () {
      bool isStable(Record parameter) =>
          QueryKey('n', parameter).hasStableStorageKey;

      expect(isStable((const _OnlyType(),)), isFalse);
      expect(isStable((filter: const _OnlyType())), isFalse);
      expect(isStable((page: 1, filter: const _OnlyType())), isFalse);
      expect(isStable((filters: const [_OnlyType()])), isFalse);
      expect(isStable((1, 2, 3, const _OnlyType())), isFalse);

      expect(isStable((filter: const _Named('A'))), isTrue);
      expect(isStable((sort: 'name', name: 'sort')), isTrue);
      expect(isStable((type: 'String', id: 'int')), isTrue);
      expect(isStable((mode: _Mode.dark, at: DateTime(2026))), isTrue);
      expect(isStable(("Instance of 'x'",)), isTrue);
      expect(isStable((ids: const [1, 2], tag: null)), isTrue);
    });

    test('tells null fields from the text "null"', () {
      String keyOf(Record parameter) => QueryKey('n', parameter).storageKey;

      expect(keyOf((a: null, b: 'null')), isNot(keyOf((a: 'null', b: null))));
      expect(keyOf((a: 'x', b: 'y')), 'trooper:1:n:(a%3A%20x%2C%20b%3A%20y)');
    });

    test('flags a text that looks like another named field', () {
      bool isStable(Record parameter) =>
          QueryKey('n', parameter).hasStableStorageKey;

      expect(isStable((a: '1, b: 2', b: '3')), isFalse);
      expect(isStable((a: '1, c: 2', b: '3')), isTrue);
      expect(isStable((a: (b: 1, c: 2), c: 3)), isTrue);
    });
  });

  group('L2 persistence by parameter', () {
    QueryTrooper<String, ({_Named f})> make(
      StorageBackend storage, {
      TelemetryHub? telemetry,
    }) => QueryTrooper(
      namespace: 'by_param',
      fetch: (p) async => 'data-for-${p.f.id}',
      persist: storage.string,
      telemetry: telemetry,
    );

    test(
      'stable parameters are restored per value after a cold start',
      () async {
        final storage = InMemoryStorageBackend();
        final writer = make(storage);
        await writer.get((f: const _Named('A')));
        await writer.get((f: const _Named('B')));
        await pumpEventQueue();
        await writer.dispose();
        expect(storage.count, 2);

        // A parameter change always fetches, so read each value cold.
        var calls = 0;
        for (final id in ['A', 'B']) {
          final reader = QueryTrooper<String, ({_Named f})>(
            namespace: 'by_param',
            fetch: (_) async {
              calls++;
              return 'network';
            },
            persist: storage.string,
          );
          expect(await reader.get((f: _Named(id))), 'data-for-$id');
          await reader.dispose();
        }
        expect(calls, 0);
      },
    );

    test('unstable parameters skip L2 and report it once', () async {
      final storage = InMemoryStorageBackend();
      final hub = TelemetryHub.isolated();
      final events = <PersistenceErrorEvent>[];
      hub.events
          .where((e) => e is PersistenceErrorEvent)
          .cast<PersistenceErrorEvent>()
          .listen(events.add);
      final q = QueryTrooper<String, ({_Opaque f})>(
        namespace: 'opaque',
        fetch: (p) async => p.f.id,
        persist: storage.string,
        telemetry: hub,
      );
      final uncaught = await uncaughtErrorsOf(() async {
        await q.get((f: const _Opaque('A')));
        await q.get((f: const _Opaque('B')));
      });
      expect(storage.count, 0);
      expect(events, hasLength(1));
      expect(events.single.error, isA<TrooperStorageException>());
      expect(uncaught, [events.single.error], reason: 'seen in debug builds');
      await q.dispose();
    });
  });
}
