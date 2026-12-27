import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:trooper/testing.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import '../helpers/app.dart';
import '../helpers/controllers.dart';

class Animal {
  const Animal(this.name);
  final String name;
}

class Cat extends Animal {
  const Cat(super.name);
}

class Dog extends Animal {
  const Dog(super.name);
}

void main() {
  late FakeApi api;
  late ShopController c;
  setUp(() {
    api = FakeApi();
    c = ShopController(api);
  });
  Widget text(BuildContext context, Object? data) => Text('$data');

  group('one failing callback', () {
    /// Shows [child] in a zone that records uncaught errors, like
    /// `PlatformDispatcher.onError` in an app.
    Future<List<Object>> showGuarded(WidgetTester tester, Widget child) async {
      final errors = <Object>[];
      await runZonedGuarded(
        () => tester.show(child),
        (error, _) => errors.add(error),
      );
      return errors;
    }

    testWidgets('onData that throws does not freeze the builders below', (
      tester,
    ) async {
      final feed = FakeAccessor<String, ()>();
      final errors = await showGuarded(
        tester,
        TrooperListener(
          feed,
          onData: (_, _) => throw StateError('bug in the app'),
          child: TrooperBuilder(feed, data: text),
        ),
      );
      feed.emitData('news');
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isStateError);
      expect(errors, isEmpty);
      expect(find.text('news'), findsOneWidget);
    });

    testWidgets('selector that throws does not freeze other builders', (
      tester,
    ) async {
      final cart = FakeAccessor<List<String>, ()>(initialData: ['a']);
      final errors = await showGuarded(
        tester,
        Column(
          children: [
            TrooperBuilder(cart.select((items) => items.first), data: text),
            TrooperBuilder(cart, data: (_, items) => Text('n=${items.length}')),
          ],
        ),
      );
      cart.emitData([]);
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isStateError);
      expect(errors, isEmpty);
      expect(find.text('n=0'), findsOneWidget);
    });

    testWidgets('selector that throws at first leaves no listener behind', (
      tester,
    ) async {
      final cart = FakeAccessor<List<String>, ()>(initialData: []);
      final errors = await showGuarded(
        tester,
        TrooperBuilder(cart.select((items) => items.first), data: text),
      );
      expect(tester.takeException(), isStateError);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      cart.emitData(['a']);
      await tester.pumpAndSettle();
      expect(cart.hasListeners, isFalse);
      expect(errors, isEmpty);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());
  });

  group('user change', () {
    testWidgets('a source that cancels every load is not asked forever', (
      tester,
    ) async {
      api.failure = const TrooperCancelledException();
      await tester.show(TrooperBuilder(c.feed, data: text));
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.finish(c);
      expect(api.requests.length, inInclusiveRange(2, 4));
    });

    testWidgets('clear() and a load in one go hide the old data', (
      tester,
    ) async {
      api.answers['feed'] = 'secret of Ann';
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      api
        ..answers['feed'] = 'feed of Bob'
        ..gate = Completer();
      c.clear();
      c.feed.trigger(());
      await tester.pump();
      await tester.pump();
      final visible = find.text('secret of Ann').evaluate().length;
      api.gate!.complete();
      await tester.pumpAndSettle();
      await tester.finish(c);
      expect(visible, 0);
    });

    testWidgets('didChangeDependencies() hides the old data', (tester) async {
      api.answers['feed'] = 'secret of Ann';
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      api
        ..failure = 'not allowed'
        ..gate = null;
      await c.didChangeDependencies();
      await tester.pumpAndSettle();
      expect(c.feed.current(), isA<DataError<String>>());
      expect(c.feed.current().errorOrNull, 'not allowed');
      final visible = find.text('secret of Ann').evaluate().length;
      await tester.finish(c);
      expect(visible, 0);
    });

    testWidgets('clear() returns local state to its initial value', (
      tester,
    ) async {
      c.cart.set(['a'], ());
      await tester.show(TrooperBuilder(c.cart, data: text));
      await tester.pumpAndSettle();
      expect(find.text('[a]'), findsOneWidget);
      c.clear();
      await tester.pumpAndSettle();
      expect(find.text('[]'), findsOneWidget);
      await tester.finish(c);
    });

    testWidgets('clear() twice while loading still loads', (tester) async {
      await tester.show(TrooperBuilder(c.feed, data: text));
      await tester.pumpAndSettle();
      api.gate = Completer();
      c.clear();
      await tester.pump();
      await tester.pump();
      expect(api.requests, hasLength(2));
      c.clear();
      await tester.pump();
      api.gate!.complete();
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final shown = find.text('feed').evaluate().length;
      final state = c.feed.current();
      await tester.finish(c);
      expect(shown, 1, reason: 'state is $state after 50 seconds');
    });
  });

  group('parameters', () {
    testWidgets('with storage, a new parameter never shows the old data', (
      tester,
    ) async {
      final storage = InMemoryStorageBackend();
      final search = QueryTrooper<String, ({String term})>(
        namespace: 'search',
        fetch: (p) => api('result of ${p.term}'),
        codec: TrooperCodec.string,
        config: TrooperConfig(
          storage: storage,
          retryPolicy: RetryPolicy.none(),
        ),
      );
      await tester.show(
        TrooperBuilder(search.withParams((term: 'a')), data: text),
      );
      await tester.pumpAndSettle();
      expect(find.text('result of a'), findsOneWidget);
      api.failure = 'offline';
      await tester.show(
        TrooperBuilder(search.withParams((term: 'b')), data: text),
      );
      final first = find.text('result of a').evaluate().length;
      await tester.pumpAndSettle();
      final state = search.current();
      final later = find.text('result of a').evaluate().length;
      await tester.pumpWidget(const SizedBox());
      search.dispose().ignore();
      await tester.pump(const Duration(minutes: 10));
      expect((first, later), (0, 0), reason: 'state is $state');
    });

    testWidgets('feed and feed.accessor are one query, no false alarm', (
      tester,
    ) async {
      await tester.show(
        Column(
          children: [
            TrooperBuilder(c.feed, data: text),
            TrooperBuilder(c.feed.accessor, data: text),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final error = tester.takeException();
      await tester.finish(c);
      expect(error, isNull);
    });
  });

  group('without a cache', () {
    testWidgets('inserting a row on top keeps the others', (tester) async {
      c = ShopController(api, config: const TrooperConfig.noCache());
      Widget rows(List<int> ids) => Column(
        children: [
          for (final id in ids) TrooperBuilder(c.items[id], data: text),
        ],
      );
      await tester.show(rows([1, 2]));
      await tester.pumpAndSettle();
      api.requests.clear();
      await tester.show(rows([3, 1, 2]));
      final still =
          find.text('item 1').evaluate().length +
          find.text('item 2').evaluate().length;
      await tester.pumpAndSettle();
      final requests = [...api.requests];
      await tester.finish(c);
      expect(still, 2, reason: 'requests: $requests');
      expect(requests, ['item 3']);
    });

    testWidgets('inserting a row on top keeps streams connected', (
      tester,
    ) async {
      final connects = <int>[];
      final prices = KeyedStreamTrooper<int, String, ()>(
        namespace: 'prices',
        streamFactory: (id, _, _) {
          connects.add(id);
          return Stream.multi((l) => l.add('price $id'));
        },
      );
      Widget rows(List<int> ids) => Column(
        children: [
          for (final id in ids) TrooperBuilder(prices[id], data: text),
        ],
      );
      await tester.show(rows([1, 2]));
      await tester.pumpAndSettle();
      connects.clear();
      await tester.show(rows([3, 1, 2]));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      prices.dispose().ignore();
      await tester.pump(const Duration(minutes: 10));
      expect(connects, [3]);
    });
  });

  group('closed while mounted', () {
    testWidgets('a scheduled reload survives a dispose in that frame', (
      tester,
    ) async {
      // A dialog or an overlay outside of the scope still shows the feed.
      var user = 'Ann';
      late StateSetter setUser;
      final outside = ValueNotifier<ShopController?>(null);
      addTearDown(outside.dispose);
      final created = <ShopController>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              StatefulBuilder(
                builder: (_, setState) {
                  setUser = setState;
                  return TrooperScope.builder(
                    key: ValueKey(user),
                    create: (_) {
                      final controller = ShopController(api);
                      created.add(controller);
                      return controller;
                    },
                    builder: (_, c) => TrooperBuilder(c.feed, data: text),
                  );
                },
              ),
              ValueListenableBuilder(
                valueListenable: outside,
                builder: (_, c, _) => c == null
                    ? const SizedBox()
                    : TrooperBuilder(c.feed, data: text),
              ),
            ],
          ),
        ),
      );
      outside.value = created.single;
      await tester.pumpAndSettle();
      created.single.clear();
      setUser(() => user = 'Bob');
      await tester.pump();
      await tester.pump();
      final error = tester.takeException();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
      expect(error, isNull);
    });

    testWidgets('keyed data stays after dispose, also on a rebuild', (
      tester,
    ) async {
      await tester.show(TrooperBuilder(c.items[1], data: text));
      await tester.pumpAndSettle();
      c.dispose().ignore();
      await tester.pumpAndSettle();
      expect(find.text('item 1'), findsOneWidget);
      await tester.show(TrooperBuilder(c.items[1], data: text));
      await tester.pump();
      final kept = find.text('item 1').evaluate().length;
      await tester.finish(c);
      expect(kept, 1);
    });
  });

  group('types', () {
    testWidgets('select() of another subtype can replace the source', (
      tester,
    ) async {
      final zoo = FakeAccessor<(Cat, Dog), ()>(
        initialData: (const Cat('Tom'), const Dog('Rex')),
      );
      // For example getters of a controller.
      final cat = zoo.select((z) => z.$1);
      final dog = zoo.select((z) => z.$2);
      Widget card(Accessor<Animal, ()> animal) =>
          TrooperBuilder(animal, data: (_, a) => Text(a.name));
      await tester.show(card(cat));
      await tester.show(card(dog));
      expect(tester.takeException(), isNull);
      expect(find.text('Rex'), findsOneWidget);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

    testWidgets('a selected String can be replaced by a String? source', (
      tester,
    ) async {
      final user = FakeAccessor<String, ()>(initialData: 'Ann');
      final nick = FakeAccessor<String?, ()>(initialData: 'Annie');
      final name = user.select((u) => u.toUpperCase());
      Widget label(Accessor<String?, ()> source) =>
          TrooperBuilder(source, data: (_, name) => Text(name ?? '-'));
      await tester.show(label(name));
      await tester.show(label(nick));
      expect(tester.takeException(), isNull);
      expect(find.text('Annie'), findsOneWidget);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());

    testWidgets('and() of another subtype can replace the source', (
      tester,
    ) async {
      final tom = FakeAccessor<Cat, ()>(initialData: const Cat('Tom'));
      final rex = FakeAccessor<Dog, ()>(initialData: const Dog('Rex'));
      final age = FakeAccessor<int, ()>(initialData: 3);
      Widget card(Accessor<(Animal, int), ()> animal) =>
          TrooperBuilder(animal, data: (_, a) => Text(a.$1.name));
      await tester.show(card(tom.and(age)));
      await tester.show(card(rex.and(age)));
      expect(tester.takeException(), isNull);
      expect(find.text('Rex'), findsOneWidget);
    }, experimentalLeakTesting: LeakTesting.settings.withIgnoredAll());
  });

  group('select() that returns a new list', () {
    testWidgets('onData does not report what it finds', (tester) async {
      final cart = FakeAccessor<List<String>, ()>(initialData: ['a', 'b']);
      final reports = <Object>[];
      await tester.show(
        TrooperListener(
          cart.select((items) => items.where((i) => i != 'b').toList()),
          onData: (_, items) => reports.add(items),
          child: const SizedBox(),
        ),
      );
      await tester.pumpAndSettle();
      expect(reports, isEmpty);
    });

    testWidgets('onData stays silent when the parent rebuilt and nothing is '
        'new', (tester) async {
      const items = ['a', 'b'];
      final cart = FakeAccessor<List<String>, ()>(initialData: items);
      final reports = <Object>[];
      Widget listener() => TrooperListener(
        cart.select((items) => items.where((i) => i != 'b').toList()),
        onData: (_, items) => reports.add(items),
        child: const SizedBox(),
      );
      await tester.show(listener());
      await tester.show(listener());
      cart.emitRefreshing(items);
      await tester.pumpAndSettle();
      expect(reports, isEmpty);
    });

    testWidgets('a refresh without news does not rebuild', (tester) async {
      const news = ['a', 'b'];
      final feed = FakeAccessor<List<String>, ()>(initialData: news);
      final plain = Counter();
      final selected = Counter();
      await tester.show(
        Column(
          children: [
            TrooperBuilder(feed, data: plain.text()),
            TrooperBuilder(
              feed.select((items) => items.where((i) => i != 'b').toList()),
              data: selected.text(),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        feed.emitRefreshing(news);
        await tester.pumpAndSettle();
        feed.emitData(news);
        await tester.pumpAndSettle();
      }
      expect(plain.count, 1);
      expect(selected.count, 1);
    });
  });

  testWidgets('.state keeps selected data that comes from null', (
    tester,
  ) async {
    final session = FakeAccessor<String?, ()>(
      initialState: const DataLoaded(null),
    );
    await tester.show(
      TrooperBuilder.state(
        session.select((user) => user ?? 'guest'),
        builder: (_, state) => switch (state) {
          DataLoaded(:final data) ||
          DataError(staleData: final data?) => Text(data),
          _ => const Text('error page'),
        },
      ),
    );
    expect(find.text('guest'), findsOneWidget);
    session.emitError('offline');
    await tester.pumpAndSettle();
    expect(find.text('guest'), findsOneWidget);
  });

  group('and()', () {
    Widget app(Accessor<Object?, ()> source, {required List<Object> reports}) =>
        TrooperDefaults(
          onRefreshError: (_, error, _) => reports.add(error),
          child: MaterialApp(home: TrooperBuilder(source, data: text)),
        );

    testWidgets('one failure is reported once', (tester) async {
      final user = FakeAccessor<String, ()>(initialData: 'Ann');
      final cart = FakeAccessor<int, ()>(initialData: 0);
      final reports = <Object>[];
      await tester.pumpWidget(app(user.and(cart), reports: reports));
      user.emitError('offline', staleData: 'Ann');
      await tester.pumpAndSettle();
      expect(reports, ['offline']);
      cart.emitData(1);
      await tester.pumpAndSettle();
      cart.emitData(2);
      await tester.pumpAndSettle();
      expect(reports, ['offline']);
    });

    testWidgets('the failure of the second source is reported too', (
      tester,
    ) async {
      final user = FakeAccessor<String, ()>(initialData: 'Ann');
      final cart = FakeAccessor<int, ()>(initialData: 0);
      final reports = <Object>[];
      await tester.pumpWidget(app(user.and(cart), reports: reports));
      user.emitError('user failed', staleData: 'Ann');
      await tester.pumpAndSettle();
      cart.emitError('cart failed', staleData: 0);
      await tester.pumpAndSettle();
      expect(reports, ['user failed', 'cart failed']);
    });

    test('reload() completes when both are done', () async {
      final slow = Completer<String>();
      final fails = QueryTrooper<String, ()>(
        namespace: 'fails',
        fetch: (_) async => throw 'offline',
        config: const TrooperConfig(retryPolicy: RetryPolicy.none()),
      );
      final works = QueryTrooper<String, ()>(
        namespace: 'works',
        fetch: (_) => slow.future,
      );
      addTearDown(fails.dispose);
      addTearDown(works.dispose);
      var isDone = false;
      final done = fails.and(works).reload().then((_) => isDone = true);
      await pumpEventQueue();
      final early = isDone;
      slow.complete('x');
      await done;
      expect(early, isFalse);
    });
  });
}
