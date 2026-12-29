import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

/// A server that answers after a random time and fails now and then.
class Api {
  Api(this.random);
  final Random random;
  int requests = 0;
  int version = 0;

  Future<String> call(String name) async {
    requests++;
    await Future<void>.delayed(Duration(milliseconds: random.nextInt(60)));
    if (random.nextInt(8) == 0) throw 'error $requests';
    return '$name v$version';
  }
}

class StressController extends TrooperController {
  StressController(this.api, this.user);
  final Api api;
  final int user;
  static const _config = TrooperConfig(retryPolicy: RetryPolicy.none());

  late final feed = query<String, ()>(
    namespace: 'feed',
    fetch: (_) => api('u$user feed'),
    config: _config,
  );
  late final items = keyedQuery<int, String, ()>(
    namespace: 'items',
    fetch: (id, _) => api('u$user item $id'),
    config: _config,
    releaseUnwatchedKeys: true,
  );
  late final count = local<int>(namespace: 'count', initialValue: 0);
  late final _page = query<List<String>, ({() filter, int page})>(
    namespace: 'pages',
    fetch: (p) async => [await api('u$user page ${p.page}')],
    config: const TrooperConfig.noCache(retryPolicy: RetryPolicy.none()),
  );
  late final pages = loadMore<List<String>, (), int>(
    source: _page,
    initialPageParam: 1,
    nextPageParam: (last, all) => all.length < 4 ? all.length + 1 : null,
  );
}

void main() {
  for (var seed = 1; seed <= 4; seed++) {
    testWidgets('random changes, seed $seed', (tester) async {
      final random = Random(seed);
      final api = Api(random);
      final controllers = <StressController>[];
      var user = 0;
      var tiles = <int>[for (var i = 0; i < 200; i++) random.nextInt(30)];
      late StateSetter rebuild;

      // One widget type, so a tile gets sources with other data types as well.
      Widget show(Accessor<Object?, ()> source) =>
          TrooperBuilder<TrooperController, Object?>(
            source,
            data: (_, data) => _Shown(source, 'data $data'),
            loading: (_) => _Shown(source, 'loading'),
            error: (_, error, _) => _Shown(source, 'error $error'),
            switching: (_, previous) => _Shown(source, 'old $previous'),
          );
      Widget tile(StressController c, int kind) => switch (kind % 6) {
        0 => show(c.feed),
        1 => show(c.items[kind]),
        2 => show(c.count),
        3 => show(c.items[kind].select((s) => s.length)),
        4 => show(c.feed.and(c.count)),
        _ => show(c.items[kind].and(c.items[kind + 1]).select((b) => b.$1)),
      };

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (_, setState) {
              rebuild = setState;
              return TrooperScope.builder(
                key: ValueKey(user),
                create: (_) {
                  final c = StressController(api, user);
                  controllers.add(c);
                  return c;
                },
                builder: (context, c) => SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final kind in tiles) tile(c, kind),
                      TrooperMutationBuilder(
                        c.mutationFor(api),
                        builder: (_, state, run) => GestureDetector(
                          onTap: () => run(()),
                          child: Text('m ${state.isLoading}'),
                        ),
                      ),
                      TrooperBuilder(
                        c.pages,
                        data: (_, f) => Text('${f.items.length} pages'),
                        loading: (_) => const SizedBox(),
                        error: (_, _, _) => const SizedBox(),
                      ),
                      LoadMoreFooter(
                        c.pages,
                        loading: (_) => const SizedBox(height: 1),
                        error: (_, _, _) => const SizedBox(),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );

      for (var step = 0; step < 150; step++) {
        final c = controllers.last;
        switch (random.nextInt(12)) {
          case 0:
            rebuild(
              () => tiles[random.nextInt(tiles.length)] = random.nextInt(30),
            );
          case 1:
            rebuild(() => tiles.shuffle(random));
          case 2:
            rebuild(
              () => tiles = [
                for (var i = random.nextInt(200) + 1; i > 0; i--)
                  random.nextInt(30),
              ],
            );
          case 3:
            api.version++;
            c.feed.invalidate();
          case 4:
            c.items.invalidateKey(random.nextInt(30));
          case 5:
            c.items.invalidate();
          case 6:
            c.count.update((n) => n + 1);
          case 7:
            c.feed.reload().ignore();
          case 8:
            c.pages.reload().ignore();
          case 9:
            c.items.removeKey(random.nextInt(30)).ignore();
          case 10 when step % 3 == 0:
            c.clear();
          case 11 when step % 4 == 0:
            rebuild(() => user++);
          default:
            c.recover().ignore();
        }
        if (random.nextBool()) {
          await tester.pump(Duration(milliseconds: random.nextInt(40)));
        }
      }
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);

      final wrong = <String>[];
      for (final widget in tester.widgetList<_Shown>(find.byType(_Shown))) {
        final expected = switch (widget.source.current()) {
          DataLoaded(:final data) => 'data $data',
          DataError(staleData: final data?) => 'data $data',
          DataError(:final error) => 'error $error',
          DataLoading() || DataInitial() => 'loading',
        };
        // After a failure the last data stays, although the state has none.
        final keepsData =
            expected.startsWith('error') && widget.text.startsWith('data');
        if (widget.text != expected && !keepsData) {
          wrong.add('${widget.text} != $expected');
        }
        if (expected == 'loading') wrong.add('still loading: ${widget.source}');
      }
      final old = controllers.last;
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
      // ignore: invalid_use_of_internal_member
      expect(old.feed.streamController.hasListeners, isFalse);
      // ignore: invalid_use_of_internal_member
      expect(old.items.stream.hasListeners, isFalse);
      expect(wrong, isEmpty);
      // Up to 32 sources; 150 steps, few of which may reload all of them.
      expect(api.requests, lessThan(2500));
    });
  }
}

extension on StressController {
  static final Expando<TrooperMutation<String, ()>> _mutations = Expando();
  TrooperMutation<String, ()> mutationFor(Api api) =>
      _mutations[this] ??= mutation(namespace: 'm', action: (_) => api('m'));
}

class _Shown extends StatelessWidget {
  const _Shown(this.source, this.text);
  final Accessor<Object?, ()> source;
  final String text;
  @override
  Widget build(BuildContext context) => Text(text);
}
