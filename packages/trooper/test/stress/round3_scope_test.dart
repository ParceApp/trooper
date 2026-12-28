// Adversarial tests for storage.clear(), scope() and clearWith.
//
// O-01, a storage with its own clear(), is a static test.
import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

import 'stress_support.dart';

void main() {
  test('O-02 a mutation that ends after the logout shows nothing', () async {
    final storage = GatedStorage();
    final c = _Account(storage);
    final running = c.save(());
    await settle();
    await storage.clear();
    c.gate.complete();
    await running.then<void>((_) {}, onError: (_) {});
    await settle();
    final state = c.save.currentState;
    await c.dispose();
    expect(state.dataOrNull, isNull);
  });

  test('O-03 the result of a finished mutation is cleared', () async {
    final storage = GatedStorage();
    final c = _Account(storage)..gate.complete();
    await c.save(());
    await storage.clear();
    final state = c.save.currentState;
    await c.dispose();
    expect(state.dataOrNull, isNull);
  });

  test('O-05 a retry waiting for its delay loads nothing', () async {
    final storage = GatedStorage();
    var fetches = 0;
    final q = QueryTrooper<int, ()>(
      namespace: 'q',
      fetch: (_) async => ++fetches == 1 ? throw StateError('x') : fetches,
      persist: storage.integer,
      config: const TrooperConfig(
        retryPolicy: RetryPolicy(
          maxRetries: 2,
          delay: Duration(milliseconds: 5),
        ),
      ),
    );
    q.get(()).ignore();
    await settle();
    await storage.clear();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await q.dispose();
    expect((fetches, storage.data.length), (1, 0));
  });

  test('O-06 clear() twice at once deletes and completes', () async {
    final storage = GatedStorage();
    final t = LocalTrooper<String>(
      namespace: 'n',
      initialValue: '',
      persist: storage.string,
    )..set('Ada');
    await mustFinish(Future.wait([storage.clear(), storage.clear()]), 'clear');
    t.set('Bob');
    await settle();
    await t.dispose();
    expect(storage.data, hasLength(1));
  });

  test(
    'O-07 initialize() and pause() around clear() restore nothing',
    () async {
      final storage = GatedStorage();
      final c = _Account(storage);
      await c.profile.get(());
      await c.pause();
      await storage.clear();
      await c.resume();
      await c.initialize();
      await settle();
      final shown = c.profile.currentData();
      await c.dispose();
      expect((shown, storage.data.length), (null, 0));
    },
  );
}

class _Account extends TrooperController {
  _Account(this.storage) : super(clearWith: storage);
  final StorageBackend storage;
  final Completer<void> gate = Completer<void>();
  late final profile = query<String, ()>(
    namespace: 'profile',
    fetch: (_) async => 'Ada',
    persist: storage.string,
  );
  late final save = mutation<String, ()>(
    namespace: 'save',
    action: (_) async {
      await gate.future;
      return 'Ada';
    },
  );
}
