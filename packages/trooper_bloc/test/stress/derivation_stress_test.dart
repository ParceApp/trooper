import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/testing.dart';
import 'package:trooper_bloc/trooper_bloc.dart';

import '../helpers/text_blocs.dart';

LocalTrooper<String, ()> local(String name) =>
    LocalTrooper(namespace: name, initialValue: '0');

void main() {
  test('updates of one source in one turn lead to one state', () async {
    final source = local('a');
    final tubit = TextTubit([source]);
    await pumpEventQueue();
    final states = <String>[];
    final sub = tubit.stream.listen(states.add);
    source
      ..set('1', ())
      ..set('2', ())
      ..set('3', ());
    await pumpEventQueue();
    await sub.cancel();
    await tubit.close();
    await source.dispose();
    expect(states, ['3']);
  });

  test('resume never jumps back to older values', () async {
    final source = local('a');
    final tubit = TextTubit([source]);
    await pumpEventQueue();
    final states = <String>[];
    final sub = tubit.stream.listen(states.add);
    tubit.pause();
    source
      ..set('1', ())
      ..set('2', ())
      ..set('3', ());
    tubit.resume();
    await pumpEventQueue();
    await sub.cancel();
    await tubit.close();
    await source.dispose();
    expect(states, ['3']);
  });

  test('a collection and one of its keys never disagree', () async {
    final users = KeyedLocalTrooper<int, String, ()>(
      namespace: 'users',
      initialValue: '',
    )..setKey(1, 'old', ());
    final tubit = _FlexTubit(
      (tubit, emit) {
        emit('${tubit.a.dataOrNull} ${tubit.b.dataOrNull}');
        return .handled;
      },
      a: (t) => t.observe(users.accessor),
      b: (t) => t.watch(users[1]),
    );
    await pumpEventQueue();
    final states = <String>[];
    final sub = tubit.stream.listen(states.add);
    users.setKey(1, 'new', ());
    await pumpEventQueue();
    await sub.cancel();
    await tubit.close();
    await users.dispose();
    expect(states, ['{1: new} new']);
  });

  test('a handler sees the data it just refreshed', () async {
    var fetches = 0;
    final query = QueryTrooper<String, ()>(
      namespace: 'user',
      fetch: (_) async => 'v${++fetches}',
    );
    final tloc = TextTloc([query]);
    await pumpEventQueue();
    String? seen;
    tloc.add(
      RunEvent((_) async {
        await query.refresh(());
        seen = tloc.watched.single.dataOrNull;
      }),
    );
    await pumpEventQueue();
    await tloc.close();
    await query.dispose();
    expect(seen, 'v2');
  });

  test('two quick increments both count', () async {
    final counter = local('counter');
    final tubit = TextTubit([counter]);
    await pumpEventQueue();
    void increment() =>
        counter.set('${int.parse(tubit.watched.single.dataOrNull!) + 1}', ());
    increment();
    increment();
    await pumpEventQueue();
    final state = tubit.state;
    await tubit.close();
    await counter.dispose();
    expect(state, '2');
  });

  test('an invalidated, still watched feed loads again', () async {
    final pages = QueryTrooper<List<String>, ({() filter, int page})>(
      namespace: 'pages',
      fetch: (p) async => ['item ${p.page}'],
    );
    final feed = LoadMore<List<String>, (), int>(
      source: pages,
      initialPageParam: 0,
      nextPageParam: (_, _) => null,
    );
    final tubit = _FlexTubit((tubit, emit) {
      if (!tubit.a.hasData) return .unhandled;
      emit('data');
      return .handled;
    }, a: (t) => t.watch(feed));
    await pumpEventQueue();
    expect(tubit.state, 'data');
    final states = <String>[];
    final sub = tubit.stream.listen(states.add);
    feed.invalidate();
    await pumpEventQueue();
    final state = tubit.state;
    await sub.cancel();
    await tubit.close();
    await feed.dispose();
    await pages.dispose();
    expect(state, 'data', reason: 'the screen shows a spinner forever');
    expect(states, isEmpty, reason: 'invalidate() keeps data visible');
  });

  test('reopening a screen retries a failed uncached query', () async {
    var fetches = 0;
    final query = QueryTrooper<String, ()>(
      namespace: 'user',
      config: const TrooperConfig.noCache(),
      fetch: (_) async => ++fetches == 1 ? throw 'offline' : 'Ada',
    );
    final states = await _openTwice(query);
    await query.dispose();
    expect(states, ['error: offline', 'Ada']);
  });

  test('reopening a screen reloads an uncached query', () async {
    var fetches = 0;
    final query = KeyedQueryTrooper<int, String, ()>(
      namespace: 'balance',
      config: const TrooperConfig.noCache(),
      fetch: (_, _) async => 'v${++fetches}',
    );
    final states = await _openTwice(query[1]);
    await query.dispose();
    expect(states, ['v1', 'v2']);
  });

  test('rederiving from a run does not nest zones', () async {
    // For example a "5 minutes ago" label that updates itself by a timer.
    final depths = <int>[];
    final tubit = _FlexTubit((tubit, emit) {
      depths.add(_zoneDepth());
      if (depths.length < 100) Timer.run(tubit.rederive);
      return .handled;
    });
    while (depths.length < 100) {
      await Future<void>.delayed(Duration.zero);
    }
    await tubit.close();
    expect(depths.last, depths.first);
  });

  test('a source first used in a run is frozen as well', () async {
    final user = local('user');
    final details = local('details');
    final gate = Completer<void>();
    final reads = <(Object?, Object?)>[];
    final tubit = _FlexTubit(
      (tubit, emit) async {
        if (!tubit.a.hasData) return .unhandled;
        final before = tubit.b.dataOrNull; // late final: created here
        if (!gate.isCompleted) await gate.future;
        reads.add((before, tubit.b.dataOrNull));
        return .handled;
      },
      a: (t) => t.watch(user),
      b: (t) => t.watch(details),
      listed: (t) => [t.a],
    );
    await pumpEventQueue();
    details.set('1', ());
    await pumpEventQueue();
    gate.complete();
    await pumpEventQueue();
    await tubit.close();
    await user.dispose();
    await details.dispose();
    for (final (before, after) in reads) {
      expect(after, before);
    }
  });

  test('an unwatched source has no effect anymore', () async {
    final first = FakeAccessor<String, ()>();
    final second = FakeAccessor<String, ()>();
    Watched<String>? selected;
    final tubit = _FlexTubit((_, emit) {
      if (selected?.dataOrNull case final data?) {
        emit(data);
        return .handled;
      }
      return .unhandled;
    }, listed: (_) => [?selected]);
    selected = tubit.watch(first);
    first.emitError('old');
    await pumpEventQueue();
    tubit.unwatch(selected);
    selected = tubit.watch(second);
    await pumpEventQueue();
    final state = tubit.state;
    final stillWatched = first.hasListeners;
    await tubit.close();
    expect(state, 'loading', reason: 'shows the error of the old selection');
    expect(stillWatched, isFalse);
  });

  test('a disposed collection keeps its last state', () async {
    final users = KeyedLocalTrooper<int, String, ()>(
      namespace: 'users',
      initialValue: '',
    )..setKey(1, 'Ada', ());
    final tubit = _FlexTubit((tubit, emit) {
      if (!tubit.a.hasData) return .unhandled;
      emit('${tubit.a.dataOrNull}');
      return .handled;
    }, a: (t) => t.observe(users.accessor));
    await pumpEventQueue();
    await users.dispose();
    await pumpEventQueue();
    final state = tubit.state;
    await tubit.close();
    expect(state, '{1: Ada}');
  });

  test('an outdated run emits no effects', () async {
    final source = FakeAccessor<String, ()>(initialData: '1');
    final gates = <Completer<void>>[];
    late _EffectTubit tubit;
    tubit = _EffectTubit((_, emit) async {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
      tubit.send('loaded ${tubit.a.dataOrNull}');
      return .handled;
    }, a: (t) => t.watch(source));
    final effects = <String>[];
    tubit.effects.listen(effects.add);
    await pumpEventQueue();
    source.emitData('2');
    await pumpEventQueue();
    for (final gate in gates.reversed) {
      gate.complete();
      await pumpEventQueue();
    }
    await tubit.close();
    expect(effects, ['loaded 2']);
  });

  test('random operations end in the state of the sources', () async {
    for (var seed = 0; seed < 4000; seed++) {
      await _runModel(Random(seed), reason: 'seed $seed');
    }
  });
}

/// Opens a screen for [accessor] two times in a row and returns what it shows.
Future<List<String>> _openTwice(Accessor<String, ()> accessor) async {
  final states = <String>[];
  for (var i = 0; i < 2; i++) {
    final tubit = TextTubit([accessor]);
    await pumpEventQueue();
    states.add(tubit.state);
    await tubit.close();
  }
  return states;
}

int _zoneDepth() {
  var depth = 0;
  for (Zone? zone = Zone.current; zone != null; zone = zone.parent) {
    depth++;
  }
  return depth;
}

/// Applies random operations to a [TextTubit] whose derivations finish in
/// random order, and compares its final state with that of the sources.
Future<void> _runModel(Random random, {required String reason}) async {
  final sources = [FakeAccessor<String, ()>(), FakeAccessor<String, ()>()];
  final gates = <Completer<void>>[];
  void openGate() => gates.removeAt(random.nextInt(gates.length)).complete();

  final tubit = TextTubit(
    sources,
    derive: (watched, emit) async {
      if (random.nextBool()) {
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
      }
      return joinLoaded(watched, emit);
    },
  );
  for (var i = 0; i < 25; i++) {
    final source = sources[random.nextInt(2)];
    switch (random.nextInt(9)) {
      case 0 || 1:
        source.emitData('$i');
      case 2:
        source.emitError('e$i');
      case 3:
        source.emitRefreshing('$i');
      case 4:
        tubit.pause();
      case 5:
        tubit.resume();
      case 6:
        tubit.rederive();
      case 7 when gates.isNotEmpty:
        openGate();
      default:
        await (random.nextBool() ? null : Future<void>.delayed(Duration.zero));
    }
  }
  tubit.resume();
  do {
    while (gates.isNotEmpty) {
      openGate();
    }
    await Future<void>.delayed(Duration.zero);
  } while (gates.isNotEmpty);

  final states = [for (final source in sources) source.current()];
  final expected = states.every((state) => state.isLoaded)
      ? states.map((state) => state.dataOrNull).join('+')
      : switch (states.where((state) => state.isError).firstOrNull) {
          DataError(:final error) => 'error: $error',
          _ => 'loading',
        };
  expect(tubit.state, expected, reason: reason);
  expect(tubit.errors, isEmpty, reason: reason);
  await tubit.close();
  expect(sources.any((source) => source.hasListeners), isFalse, reason: reason);
}

typedef _Open = Watched<Object?> Function(_FlexTubit tubit);

/// Tubit whose sources and derivation are supplied by the test.
class _FlexTubit extends Tubit<String> {
  _FlexTubit(this.derive, {_Open? a, _Open? b, this.listed})
    : _openA = a,
      _openB = b,
      super('init');

  final FutureOr<MatchResult> Function(_FlexTubit tubit, Emit<String> emit)
  derive;
  final _Open? _openA;
  final _Open? _openB;
  final List<Watched<Object?>> Function(_FlexTubit tubit)? listed;
  late final Watched<Object?> a = _openA!(this);
  late final Watched<Object?> b = _openB!(this);

  @override
  List<Watched<Object?>> get sources =>
      listed?.call(this) ?? [if (_openA != null) a, if (_openB != null) b];

  @override
  FutureOr<MatchResult> matchSources(Emit<String> emit) => derive(this, emit);

  @override
  void onAnyLoading(Emit<String> emit) => emit('loading');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      emit('error: $error');
}

class _EffectTubit extends _FlexTubit with Effects<String> {
  _EffectTubit(super.derive, {super.a});
  void send(String effect) => emitEffect(effect);
}
