import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import '../fixtures/delegating_storage_backend.dart';

/// Holds every write open until its gate in [gates] completes.
class _GatedWrites extends DelegatingStorageBackend {
  final List<Completer<void>> gates = [];

  @override
  Future<void> write(String key, String value) async {
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    await inner.write(key, value);
  }
}

class _SyncThrowingWrites extends DelegatingStorageBackend {
  @override
  Future<void> write(String key, String value) => throw StateError('disk');
}

LocalTrooper<String, ()> _theme(StorageBackend storage) {
  final trooper = LocalTrooper<String, ()>(
    namespace: 'theme',
    initialValue: 'system',
    persist: storage.string,
  );
  addTearDown(trooper.dispose);
  return trooper;
}

Future<String?> _stored(_GatedWrites storage) async {
  final raw = await storage.inner.read(const QueryKey('theme', ()).storageKey);
  return raw == null ? null : StorageEnvelope.decode(raw).payload;
}

void main() {
  test('a slow earlier write does not replace a later one', () async {
    final storage = _GatedWrites();
    _theme(storage)
      ..set('light', ())
      ..set('dark', ());

    // The second write starts only after the first one has finished.
    expect(storage.gates, hasLength(1));
    storage.gates[0].complete();
    await pumpEventQueue();
    storage.gates[1].complete();
    await pumpEventQueue();

    expect(await _stored(storage), 'dark');
  });

  test(
    'a write running during reset() does not bring the value back',
    () async {
      final storage = _GatedWrites();
      _theme(storage)
        ..set('dark', ())
        ..reset(());

      storage.gates.single.complete();
      await pumpEventQueue();

      expect(await _stored(storage), isNull);
    },
  );

  test('a write running during invalidate() is purged too', () async {
    final storage = _GatedWrites();
    final trooper = _theme(storage)
      ..set('dark', ())
      ..invalidate();
    final read = trooper.get(());

    storage.gates.single.complete();

    expect(await read, 'system');
    expect(await storage.inner.getAllKeys(), isEmpty);
  });

  test('clearAll() completes when the entries are deleted', () async {
    final storage = _GatedWrites();
    final trooper = KeyedLocalTrooper<String, String, ()>(
      namespace: 'drafts',
      initialValue: '',
      persist: storage.string,
    )..setKey('a', 'Hello', ());
    addTearDown(trooper.dispose);

    final cleared = trooper.clearAll();
    storage.gates.single.complete();
    await cleared;

    expect(await storage.inner.getAllKeys(), isEmpty);
  });

  test('get() does not wait for a purge that waits for a write', () async {
    final storage = _GatedWrites();
    final trooper = _theme(storage)
      ..set('dark', ())
      ..invalidate();

    expect(await trooper.get(()), 'system');
    expect(storage.gates.single.isCompleted, isFalse);
  });

  test('a write that never ends does not block the purge for good', () {
    fakeAsync((async) {
      final storage = _GatedWrites();
      storage.inner.write(const QueryKey('theme', (1,)).storageKey, 'old');
      final trooper = _theme(storage)..set('dark', ());
      async.flushMicrotasks();

      trooper.invalidate();
      async.elapse(const Duration(seconds: 4));
      expect(storage.inner.count, 1);
      async.elapse(const Duration(seconds: 1));
      expect(storage.inner.count, 0);
    });
  });

  test('a failed write does not block the next one', () async {
    final storage = _GatedWrites();
    _theme(storage)
      ..set('light', ())
      ..set('dark', ());

    storage.gates[0].completeError(StateError('disk'));
    await pumpEventQueue();
    storage.gates[1].complete();
    await pumpEventQueue();

    expect(await _stored(storage), 'dark');
  });

  test('a backend that throws synchronously does not break set()', () {
    expect(_theme(_SyncThrowingWrites()).set('dark', ()), 'dark');
  });
}
