import 'dart:async';

import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

/// Storage whose operations wait for a gate, so a test decides exactly when
/// each read or write finishes.
base class GatedStorage extends StorageBackend {
  final Map<String, String> data = {};
  Completer<void>? readGate;
  Completer<void>? writeGate;

  int reads = 0;
  int writes = 0;
  int deletes = 0;
  int keyScans = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    // Like a real disk read: the value is taken when the read starts.
    final value = data[key];
    await readGate?.future;
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    await writeGate?.future;
    data[key] = value;
  }

  @override
  Future<String?> delete(String key) async {
    deletes++;
    return data.remove(key);
  }

  @override
  Future<Set<String>> getAllKeys() async {
    keyScans++;
    return data.keys.toSet();
  }

  /// Seeds a persisted entry as an earlier app session would have left it.
  void seed(
    QueryKey key,
    String payload, {
    Duration ttl = const Duration(hours: 1),
    Duration age = Duration.zero,
  }) {
    final createdAt = DateTime.now().subtract(age);
    data[key.storageKey] = StorageEnvelope(
      payload: payload,
      createdAt: createdAt,
      expiresAt: createdAt.add(ttl),
      timeToLiveMillis: ttl.inMilliseconds,
    ).encode();
  }
}

/// Lets queued microtasks and zero-duration timers run.
Future<void> settle([int turns = 20]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Fails with [reason] instead of blocking the suite if [future] hangs.
Future<T> mustFinish<T>(
  Future<T> future,
  String reason, [
  Duration limit = const Duration(milliseconds: 500),
]) => future.timeout(limit, onTimeout: () => fail('Hangs: $reason'));

/// Runs [body] and returns the errors nobody handled.
Future<List<Object>> uncaughtErrorsOf(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(
    () => body().then(
      (_) => done.complete(),
      onError: (Object e, StackTrace st) => done.completeError(e, st),
    ),
    (error, _) => errors.add(error),
  );
  await done.future;
  await settle();
  return errors;
}
