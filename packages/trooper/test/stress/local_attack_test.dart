// Adversarial tests for LocalTrooper and KeyedLocalTrooper.
import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  LocalTrooper<String, ()> theme(GatedStorage storage) => LocalTrooper(
    namespace: 'theme',
    initialValue: 'system',
    codec: TrooperCodec.string,
    config: TrooperConfig(storage: storage),
  );

  test('L-01 initialize() restores the persisted value', () async {
    final storage = GatedStorage()..seed(const QueryKey('theme', ()), 'dark');
    final t = theme(storage);
    await t.initialize();
    final value = t.currentData();
    await t.dispose();
    expect(value, 'dark');
  });

  test('L-02 a persisted setting outlives the default cache TTL', () async {
    final storage = GatedStorage();
    final t = theme(storage)..set('dark', ());
    await settle();
    final envelope = StorageEnvelope.decode(storage.data.values.single);
    await t.dispose();
    expect(envelope.expiresAt, isNull, reason: 'lost after one minute');
  }, skip: 'Needs the storage changes of the codec work');

  test('L-03 a setting stored two minutes ago is still there', () async {
    final storage = GatedStorage()
      ..seed(
        const QueryKey('theme', ()),
        'dark',
        ttl: const TrooperConfig().timeToLive,
        age: const Duration(minutes: 2),
      );
    final t = theme(storage);
    final value = await t.get(());
    await settle();
    await t.dispose();
    expect(value, 'dark');
    expect(storage.data, isNotEmpty);
  }, skip: 'Needs the storage changes of the codec work');

  test('L-04 null is a value: get() returns it after set(null)', () async {
    final t = LocalTrooper<int?, ()>(namespace: 'selected', initialValue: 1);
    t.set(null, ());
    final value = await t.get(());
    await t.dispose();
    expect(value, isNull);
  }, skip: 'Needs the storage changes of the codec work');

  test('L-05 null is a value: update() passes it to transform', () async {
    final t = LocalTrooper<int?, ()>(namespace: 'selected', initialValue: 1);
    t.set(null, ());
    int? seen = -1;
    t.update((c) => seen = c, ());
    await t.dispose();
    expect(seen, isNull);
  }, skip: 'Needs the storage changes of the codec work');

  test('L-06 didChangeDependencies keeps local state', () async {
    final t = LocalTrooper<String, ()>(namespace: 't', initialValue: 'a');
    t.set('b', ());
    await t.didChangeDependencies();
    final state = t.current();
    await t.dispose();
    expect(state, isA<DataLoaded<String>>());
    expect(state.dataOrNull, 'b', reason: 'a token refresh wipes the input');
  });

  test('L-07 keyed didChangeDependencies keeps local state', () async {
    final t = KeyedLocalTrooper<int, String, ()>(
      namespace: 't',
      initialValue: 'a',
    );
    t.setKey(1, 'b', ());
    await t.didChangeDependencies();
    final state = t.currentKey(1);
    await t.dispose();
    expect(state.dataOrNull, 'b');
  });

  test('L-08 invalidating a controller keeps persisted drafts', () async {
    final storage = GatedStorage();
    final c = _Editor(storage);
    c.draft.set('three hours of work', ());
    await settle();
    await c.save(());
    await settle();
    final value = c.draft.currentData();
    await c.dispose();
    expect(value, 'three hours of work');
    expect(storage.data, isNotEmpty);
  });

  test('L-09 keyed refresh(()) does not delete persisted values', () async {
    final storage = GatedStorage();
    final t = KeyedLocalTrooper<int, String, ()>(
      namespace: 'drafts',
      initialValue: '',
      codec: TrooperCodec.string,
      config: TrooperConfig(storage: storage),
    );
    t.setKey(1, 'draft', ());
    await settle();
    await t.refresh(());
    await settle();
    await t.dispose();
    expect(storage.data, isNotEmpty);
  });
}

class _Editor extends TrooperController {
  _Editor(StorageBackend storage) : super(defaultStorage: storage);

  late final draft = local<String, ()>(
    namespace: 'draft',
    initialValue: '',
    codec: TrooperCodec.string,
  );

  late final save = mutation<void, ()>(
    namespace: 'save',
    action: (_) async {},
    // The pattern shown in the README and the TrooperController docs.
    invalidateOnSuccess: [this],
  );
}
