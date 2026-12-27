import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

void main() {
  test('resume() during a slow pause() ends resumed', () async {
    final c = _App();
    final source = c.feed.watch(initialParameter: ()).listen((_) {});
    await pumpEventQueue();
    expect(c.feed.isConnected, isTrue);

    final pausing = c.pause();
    await c.resume();
    c.pauseGate.complete();
    await pausing;
    await pumpEventQueue();
    expect(c.feed.isPaused, isFalse);
    expect(c.feed.isConnected, isTrue);

    await source.cancel();
    await c.dispose();
  });

  test('a child first used after initialize() is initialized', () async {
    final c = _App();
    await c.initialize();
    final page = c.page;
    await pumpEventQueue();
    expect(page.inits, 1);
    await c.dispose();
  });

  test('initialize() runs once, but again after a failure', () async {
    final page = _Page();
    await Future.wait([page.initialize(), page.initialize()]);
    await page.initialize();
    expect(page.inits, 1);
    await page.dispose();

    final broken = _Broken();
    await expectLater(broken.initialize(), throwsStateError);
    await broken.initialize();
    expect(broken.attempts, 2);
    await broken.dispose();
  });

  test('the last controller disposes a shared cache', () async {
    final cache = CacheStore();
    final app = _WithCache(cache);
    final page = _WithCache(cache);
    await page.dispose();
    expect(await app.value.get(()), 1);
    await app.dispose();
    expect(
      () => cache.getEntry<int>(const QueryKey('n', ())),
      throwsStateError,
    );
  });

  test('invalidate() keeps local values, clearAll() resets them', () async {
    final c = _Editor();
    c.draft.set('text', ());
    c.drafts.setKey(1, 'text', ());
    c.invalidate();
    expect(c.draft.currentData(), 'text');
    expect(c.drafts.currentKeyData(1), 'text');
    c.clearAll();
    expect(c.draft.currentData(), isNot('text'));
    expect(c.drafts.currentKeyData(1), '');
    await c.dispose();
  });

  test('clearAll() reaches child controllers without loading', () async {
    var loads = 0;
    final c = _Parent(() => ++loads);
    final sub = c.child.value
        .watch(initialParameter: (), eager: true)
        .listen((_) {});
    await pumpEventQueue();
    c.clearAll();
    await pumpEventQueue();
    expect(c.child.value.current(), isA<DataInitial<int>>());
    expect(loads, 1);
    c.child.value.trigger(());
    await pumpEventQueue();
    c.invalidate();
    expect(c.child.value.current(), isA<DataRefreshing<int>>());
    await pumpEventQueue();
    expect(loads, 3);
    await sub.cancel();
    await c.dispose();
  });

  test('recover() of a failed feed sends one request', () async {
    final c = _Feed();
    await expectLater(c.feed.get(()), throwsStateError);
    c.isOnline = true;
    await c.recover();
    await pumpEventQueue();
    expect(c.feed.currentData()?.items, [1]);
    expect(c.requests, 2);
    await c.dispose();
  });
}

class _App extends TrooperController {
  final pauseGate = Completer<void>();
  late final feed = stream<int, ()>(
    namespace: 'feed',
    streamFactory: (_, _) => StreamController<int>().stream,
  );
  late final page = manage(_Page());

  @override
  Future<void> onPause() => pauseGate.future;
}

class _Page extends TrooperController {
  int inits = 0;

  @override
  void onInit() => inits++;
}

class _Broken extends TrooperController {
  int attempts = 0;

  @override
  void onInit() {
    if (++attempts == 1) throw StateError('offline');
  }
}

class _WithCache extends TrooperController {
  _WithCache(CacheStore cache) : super(defaultCache: cache);
  late final value = query<int, ()>(namespace: 'n', fetch: (_) async => 1);
}

class _Editor extends TrooperController {
  late final draft = local<String, ()>(namespace: 'draft', initialValue: '');
  late final drafts = keyedLocal<int, String, ()>(
    namespace: 'drafts',
    initialValue: '',
  );
}

class _Parent extends TrooperController {
  _Parent(this.load);
  final int Function() load;
  late final child = manage(_Child(load));
}

class _Child extends TrooperController {
  _Child(this.load);
  final int Function() load;
  late final value = query<int, ()>(namespace: 'v', fetch: (_) async => load());
}

class _Feed extends TrooperController {
  bool isOnline = false;
  int requests = 0;
  late final _pages = query<List<int>, ({() filter, int page})>(
    namespace: 'pages',
    fetch: (p) async {
      requests++;
      if (!isOnline) throw StateError('offline');
      return [p.page];
    },
  );
  late final feed = loadMore(
    source: _pages,
    initialPageParam: 1,
    nextPageParam: (_, _) => null,
  );
}
