import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/src/storage/shared_storage.dart';
import 'package:trooper/trooper.dart';

void main() {
  late _Disk disk;
  late _Api api;

  setUp(() {
    disk = _Disk();
    api = _Api();
  });

  _Shop open({_Transform? transform, CacheStore? cache}) {
    final shop = _Shop(disk, api, transform: transform, cache: cache);
    addTearDown(shop.dispose);
    return shop;
  }

  bool leaks() => disk.data.values.any((value) => value.contains('user A'));

  group('clear() of the storage', () {
    test('deletes what has no scope and keeps the rest', () async {
      disk.data['settings'] = 'of the app';
      final shop = open();
      await shop.orders.get(());
      await shop.room.getKey(1, ());
      await shop.draft.setAsync('user A');
      await shop.theme.setAsync('dark');
      await _settle();
      expect(disk.data, hasLength(5));

      await disk.clear();

      expect(disk.data, hasLength(2));
      expect(disk.data, contains('settings'));
      expect(shop.theme.currentData(), 'dark');
      expect(await open().theme.get(()), 'dark');
    });

    test('empties running troopers of every kind at once', () async {
      final shop = open();
      final live = shop.live.watch().listen((_) {});
      final liveOf = shop.liveOf.watchKey(1).listen((_) {});
      await shop.orders.get(());
      await shop.room.getKey(1, ());
      await shop.live.get(());
      await shop.liveOf.getKey(1, ());
      shop.draft.set('user A');
      shop.draftOf.setKey(1, 'user A');
      final connections = api.connections;

      final cleared = disk.clear();

      expect(shop.orders.current(), isA<DataInitial<String>>());
      expect(shop.room.currentKey(1), isA<DataInitial<String>>());
      expect(shop.live.current(), isA<DataInitial<String>>());
      expect(shop.liveOf.currentKey(1), isA<DataInitial<String>>());
      expect(shop.draft.currentData(), '');
      expect(shop.draftOf.currentKeyData(1), '');
      await cleared;
      await _settle();
      expect(api.connections, connections, reason: 'loads nothing again');
      expect(disk.data, isEmpty);
      await live.cancel();
      await liveOf.cancel();
    });

    test('reaches troopers and controllers not used since the start', () async {
      final yesterday = open();
      await yesterday.orders.get(());
      await _settle();
      await yesterday.dispose();
      expect(leaks(), isTrue);

      await disk.clear();

      expect(disk.data, isEmpty);
    });

    test('drops requests that are running', () async {
      final shop = open();
      await shop.orders.get(());
      final response = api.hold();
      shop.orders.refresh(()).ignore();
      shop.room.getKey(1, ()).ignore();
      await _settle();

      await disk.clear();
      response.complete();
      await _settle();

      expect(shop.orders.currentData(), isNull);
      expect(shop.room.currentKeyData(1), isNull);
      expect(disk.data, isEmpty);
    });

    test('drops a result that is being transformed', () async {
      final gate = Completer<void>();
      final shop = open(
        transform: (data, _) async {
          await gate.future;
          return data;
        },
      );
      shop.orders.get(()).ignore();
      await _settle();

      await disk.clear();
      gate.complete();
      await _settle();

      expect(shop.orders.currentData(), isNull);
      expect(disk.data, isEmpty);
    });

    test('drops a value that is being read from the storage', () async {
      final yesterday = open();
      await yesterday.orders.get(());
      yesterday.draft.set('user A');
      await _settle();
      await yesterday.dispose();

      final shop = open();
      api.user = 'user B';
      final gate = disk.holdReads = Completer();
      final draft = shop.draft.get(());
      shop.orders.get(()).ignore();
      await _settle();
      final cleared = disk.clear();
      gate.complete();
      await cleared;
      await _settle();

      expect(await draft, '');
      expect(shop.orders.currentData(), isNot('user A'));
      expect(leaks(), isFalse);
    });

    test('shows a watching listener the next user only', () async {
      final shop = open();
      final states = <StatefulData<String>>[];
      final subscription = shop.orders
          .watch(initialParameter: (), eager: true)
          .listen(states.add);
      await _settle();
      states.clear();

      await disk.clear();
      await _settle();
      expect(states.single, isA<DataInitial<String>>());

      api.user = 'user B';
      expect(await shop.orders.get(()), 'user B');
      await _settle();
      expect(disk.data.values.single, contains('user B'));
      await subscription.cancel();
    });

    test('waits for a write of a disposed controller', () async {
      final gate = disk.holdWrites = Completer();
      final old = open();
      await old.orders.get(());
      await old.dispose();

      final cleared = disk.clear();
      api.user = 'user B';
      final next = open().orders.get(());
      await _settle();
      gate.complete();
      await cleared;

      expect(await next, 'user B');
      await _settle();
      expect(disk.data.values.single, contains('user B'));
    });

    test('keeps what is stored after it was called', () async {
      final shop = open();
      shop.draft.set('user A');

      final cleared = disk.clear();
      shop.draft.set('user B');
      await cleared;
      await _settle();

      expect(shop.draft.currentData(), 'user B');
      expect(await open().draft.get(()), 'user B');
    });

    test('can run in the onSuccess of a logout mutation', () async {
      final shop = open();
      final logout = shop.manage(
        TrooperMutation<void, ()>(
          namespace: 'logout',
          action: (_) async {},
          sideEffects: TrooperMutationSideEffects(
            onSuccess: (_, _) => disk.clear(),
          ),
        ),
      );
      await shop.orders.get(());
      await _settle();

      await logout(());

      expect(shop.orders.currentData(), isNull);
      expect(disk.data, isEmpty, reason: 'the mutation waits for clear()');

      await shop.orders.get(());
      await logout(());
      expect(disk.data, isEmpty, reason: 'it can run again');
      expect(logout.currentState, isA<DataInitial<void>>());
    });

    test('never stores a value that is not shown', () async {
      final shop = _Resetting(disk);
      addTearDown(shop.dispose);
      shop.note.set('user A');

      await disk.clear();
      await _settle();

      expect(shop.note.currentData(), '');
      expect(disk.data, isEmpty);
    });

    test('throws if an entry stays, and can be repeated', () async {
      final shop = open();
      await shop.orders.get(());
      await shop.room.getKey(1, ());
      await _settle();
      disk.failsToDelete = 'orders';

      await expectLater(disk.clear(), throwsA(isA<TrooperStorageException>()));
      expect(shop.orders.currentData(), isNull);
      expect(disk.data.keys.single, contains('orders'));

      disk.failsToDelete = null;
      await disk.clear();
      expect(disk.data, isEmpty);
    });

    test('clears a shared cache, also of a disposed controller', () async {
      final cache = CacheStore();
      addTearDown(cache.dispose);
      final old = open(cache: cache);
      await old.orders.get(());
      await old.recent.get(());
      await old.dispose();

      await disk.clear();
      api.user = 'user B';
      final next = open(cache: cache);

      expect(await next.orders.get(()), 'user B');
      expect(await next.recent.get(()), 'user B');
    });

    test('clears a shared cache without clearWith as well', () async {
      final cache = CacheStore();
      addTearDown(cache.dispose);
      QueryTrooper<String, ()> orders() {
        final trooper = QueryTrooper<String, ()>(
          namespace: 'orders',
          fetch: (_) => api.load(),
          persist: disk.string,
          cache: cache,
        );
        addTearDown(trooper.dispose);
        return trooper;
      }

      final old = orders();
      await old.get(());
      await old.dispose();

      await disk.clear();
      api.user = 'user B';

      expect(await orders().get(()), 'user B');
    });

    test('empties a visible feed without loading it again', () async {
      final shop = open();
      final states = <StatefulData<Object?>>[];
      final subscription = shop.feed.stream.listen(states.add);
      await shop.feed.get(());
      await shop.feed.fetchNextPage();
      await _settle();
      expect(shop.feed.currentData()?.pages, ['user A', 'user A']);
      final requests = api.requests;
      states.clear();

      await disk.clear();
      await _settle();

      expect(states.single, isA<DataInitial<Object?>>());
      expect(api.requests, requests);
      await subscription.cancel();
    });
  });

  group('scope()', () {
    test('returns the same scope for the same name', () {
      expect(disk.scope('session'), same(disk.scope('session')));
      expect(disk.scope('session'), isNot(same(disk.scope('device'))));
    });

    test('clear() of a scope deletes only that scope', () async {
      final session = disk.scope('session');
      final device = disk.scope('device');
      final inner = session.scope('device');
      final troopers = {
        for (final storage in [disk, session, device, inner])
          storage: LocalTrooper<String>(
            namespace: 'theme',
            initialValue: '',
            persist: storage.string,
          ),
      };
      Future<void> setAll() => Future.wait([
        for (final trooper in troopers.values) trooper.setAsync('dark'),
      ]);
      List<StorageBackend> filled() => [
        for (final MapEntry(key: storage, value: trooper) in troopers.entries)
          if (trooper.currentData() == 'dark') storage,
      ];

      await setAll();
      expect(disk.data, hasLength(4), reason: 'same namespace, own entries');

      await session.clear();
      expect(filled(), [disk, device, inner]);
      expect(disk.data, hasLength(3));

      await setAll();
      await inner.clear();
      expect(filled(), [disk, session, device]);

      await setAll();
      await disk.clear();
      expect(filled(), [session, device, inner]);
      expect(disk.data, hasLength(3));

      for (final trooper in troopers.values) {
        await trooper.dispose();
      }
    });

    test('names cannot run into each other', () async {
      const names = ['a', 'a/trooper@b', 'a/', 'ä:b', '', 'A'];
      for (final name in names) {
        await disk.scope(name).write('trooper:key', name);
      }
      await disk.scope('a').scope('b').write('trooper:key', 'nested');

      expect(disk.data, hasLength(names.length + 1));
      for (final name in names) {
        expect(await disk.scope(name).read('trooper:key'), name);
        expect(await disk.scope(name).getAllKeys(), contains('trooper:key'));
      }
    });
  });

  group('clearWith', () {
    test('clears troopers without persist and keeps other scopes', () async {
      final shop = open();
      await shop.recent.get(());
      shop.tab.set(2);
      await shop.rename(());
      await shop.child.recent.get(());
      await shop.theme.setAsync('dark');
      await shop.deviceFeed.get(());
      final response = api.hold();
      shop.recent.refresh(()).ignore();
      await _settle();

      final cleared = disk.clear();
      expect(shop.recent.currentData(), isNull);
      expect(shop.tab.currentData(), 0);
      expect(shop.rename.currentState, isA<DataInitial<String>>());
      expect(shop.child.recent.currentData(), isNull);
      expect(shop.search.calls, ['clear']);
      await cleared;
      response.complete();
      await _settle();

      expect(shop.recent.currentData(), isNull);
      expect(shop.theme.currentData(), 'dark');
      expect(shop.deviceFeed.currentData()?.pages, ['user A']);
    });

    test('a nested controller can belong to another storage', () async {
      final child = _Child(api, clearWith: disk.scope('device'));
      final parent = _Parent(child, clearWith: disk);
      addTearDown(parent.dispose);
      await child.recent.get(());

      await disk.clear();
      expect(child.recent.currentData(), 'user A');
      await disk.scope('device').clear();
      expect(child.recent.currentData(), isNull);
    });

    test('without it, troopers without persist keep their data', () async {
      final child = _Child(api);
      addTearDown(child.dispose);
      await child.recent.get(());

      await disk.clear();

      expect(child.recent.currentData(), 'user A');
    });
  });

  test('troopers that share a storage and a key write in order', () async {
    LocalTrooper<String> theme() {
      final trooper = LocalTrooper<String>(
        namespace: 'theme',
        initialValue: '',
        persist: disk.string,
      );
      addTearDown(trooper.dispose);
      return trooper;
    }

    final slow = disk.holdWrites = Completer();
    theme().set('first');
    disk.holdWrites = null;
    theme().set('second');
    await _settle();
    slow.complete();
    await _settle();

    expect(disk.data.values.single, contains('second'));
  });

  test('a storage does not keep what was disposed', () async {
    final storage = SharedStorage.of(disk);
    expect(storage.memberCount, 0);
    final shop = _Shop(disk, api)
      ..orders
      ..room
      ..recent;
    expect(storage.memberCount, 3, reason: 'the controller, orders and room');
    await shop.dispose();
    expect(storage.memberCount, 0);
  });
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

typedef _Transform = FutureOr<String> Function(String data, () parameter);

final class _Shop extends TrooperController {
  _Shop(this.storage, this.api, {this.transform, CacheStore? cache})
    : super(clearWith: storage, defaultCache: cache);

  final StorageBackend storage;
  final _Api api;
  final _Transform? transform;
  late final StorageBackend device = storage.scope('device');

  late final orders = query<String, ()>(
    namespace: 'orders',
    fetch: (_) => api.load(),
    persist: storage.string,
    sideEffects: TrooperSideEffects(transformRequestResult: transform),
  );
  late final room = keyedQuery<int, String, ()>(
    namespace: 'room',
    fetch: (_, _) => api.load(),
    persist: storage.string,
  );
  late final live = stream<String, ()>(
    namespace: 'live',
    streamFactory: (_, _) => api.connect(),
    persist: storage.string,
  );
  late final liveOf = keyedStream<int, String, ()>(
    namespace: 'liveOf',
    streamFactory: (_, _, _) => api.connect(),
    persist: storage.string,
  );
  late final draft = local<String>(
    namespace: 'draft',
    initialValue: '',
    persist: storage.string,
  );
  late final draftOf = keyedLocal<int, String>(
    namespace: 'draftOf',
    initialValue: '',
    persist: storage.string,
  );
  late final theme = local<String>(
    namespace: 'theme',
    initialValue: 'light',
    persist: device.string,
  );

  late final _pages = query<String, ({() filter, int page})>(
    namespace: 'pages',
    fetch: (_) => api.load(),
    persist: storage.string,
  );
  late final feed = loadMore(
    source: _pages,
    initialPageParam: 1,
    nextPageParam: (_, pages) => pages.length + 1,
  );
  late final deviceFeed = loadMore(
    source: query<String, ({() filter, int page})>(
      namespace: 'devicePages',
      fetch: (_) => api.load(),
      persist: device.string,
    ),
    initialPageParam: 1,
    nextPageParam: (_, _) => null,
  );

  late final recent = query<String, ()>(
    namespace: 'recent',
    fetch: (_) => api.load(),
  );
  late final tab = local<int>(namespace: 'tab', initialValue: 0);
  late final rename = mutation<String, ()>(
    namespace: 'rename',
    action: (_) => api.load(),
  );
  late final child = manage(_Child(api));
  final search = _Search();

  @override
  List<Invalidatable> get extraInvalidatables => [search];
}

final class _Child extends TrooperController {
  _Child(this.api, {super.clearWith});

  final _Api api;
  late final recent = query<String, ()>(
    namespace: 'childRecent',
    fetch: (_) => api.load(),
  );
}

final class _Parent extends TrooperController {
  _Parent(_Child child, {super.clearWith}) {
    manage(child);
  }
}

/// Sets a value while the storage is being cleared, before that value's own
/// trooper is cleared.
final class _Resetting extends TrooperController {
  _Resetting(this.storage) : super(clearWith: storage);

  final StorageBackend storage;
  late final note = local<String>(
    namespace: 'note',
    initialValue: '',
    persist: storage.string,
  );

  @override
  List<Invalidatable> get extraInvalidatables => [
    _Search(() => note.set('set while clearing')),
  ];
}

final class _Search implements Invalidatable, Clearable {
  _Search([this.onClear]);

  final void Function()? onClear;
  final calls = <String>[];

  @override
  void invalidate() => calls.add('invalidate');

  @override
  void clear() {
    calls.add('clear');
    onClear?.call();
  }
}

final class _Api {
  String user = 'user A';
  int requests = 0;
  int connections = 0;
  Completer<void>? _response;

  Completer<void> hold() => _response = Completer();

  Future<String> load() async {
    requests++;
    final result = user;
    await _response?.future;
    return result;
  }

  Stream<String> connect() async* {
    connections++;
    yield user;
    await Completer<void>().future;
  }
}

final class _Disk extends StorageBackend {
  final data = <String, String>{};
  Completer<void>? holdReads;
  Completer<void>? holdWrites;
  String? failsToDelete;

  @override
  Future<String?> read(String key) async {
    final value = data[key];
    await holdReads?.future;
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    await holdWrites?.future;
    data[key] = value;
  }

  @override
  Future<String?> delete(String key) async {
    if (failsToDelete case final text? when key.contains(text)) {
      throw StateError('disk');
    }
    return data.remove(key);
  }

  @override
  Future<Set<String>> getAllKeys() async => {...data.keys};
}
