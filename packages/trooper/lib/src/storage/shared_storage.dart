import 'dart:async';

import 'package:meta/meta.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/storage/storage_backend.dart';

/// What everything that uses one [StorageBackend] shares: the order of its
/// operations, and who is cleared together with it.
///
/// Backend calls may overlap and finish in any order. Here, writes and deletes
/// of one key run one after the other, so the last one wins. A purge waits for
/// the running ones it affects, and later ones wait for the purge. Nothing waits
/// longer than [_maxWait] for an operation that hangs.
@internal
final class SharedStorage {
  SharedStorage._(this._backend);

  /// The only instance for [backend].
  factory SharedStorage.of(StorageBackend backend) =>
      _instances[backend] ??= SharedStorage._(backend);

  static final Expando<SharedStorage> _instances = Expando();
  static const Duration _maxWait = Duration(seconds: 5);

  /// Whether [clear] is resetting the members of any storage at this moment.
  static bool get isClearingMembers => _clearingMembers > 0;
  static int _clearingMembers = 0;

  final StorageBackend _backend;

  /// The last write or delete of each key that has not finished yet. Never
  /// completes with an error.
  final Map<String, Future<void>> _changes = {};

  /// The purges that have not finished yet.
  final List<_Purge> _purges = [];

  /// The purge of [clear] while it resets the members.
  Future<void>? _clearing;

  final Map<String, StorageBackend> _scopes = {};
  final Set<_Member> _members = {};
  final Expando<_Member> _memberOf = Expando();

  // Forgets members that were never disposed.
  late final Finalizer<_Member> _finalizer = Finalizer(_members.remove);

  /// The scope called [name], always the same object.
  StorageBackend scope(String name) => _scopes[name] ??= _StorageScope(
    _backend,
    'trooper@${Uri.encodeComponent(name)}/',
  );

  /// Finds nothing for a key that a running purge deletes.
  Future<String?> read(String key) async =>
      _purges.any((purge) => purge.matches(key)) ? null : _backend.read(key);

  /// Writes [value] after the running operations of [key].
  Future<void> write(String key, String value) =>
      _change(key, () => _backend.write(key, value));

  /// Deletes [key] after its running operations.
  Future<void> delete(String key) => _change(key, () => _backend.delete(key));

  /// Deletes all keys matching [where]. Later writes and deletes wait for it.
  Future<void> purge(bool Function(String key) where) {
    // clear() has deleted everything but what was stored since it started.
    if (_clearing case final clearing? when !_changes.keys.any(where)) {
      return clearing;
    }

    final running = [
      for (final MapEntry(:key, :value) in _changes.entries)
        if (where(key)) value,
    ];
    _changes.removeWhere((key, _) => where(key));
    final result = () async {
      if (running.isNotEmpty) await _orMaxWait(running);
      final keys = await _backend.getAllKeys();
      await Future.wait(keys.where(where).map(_backend.delete));
    }();
    late final _Purge purge;
    purge = (
      matches: where,
      done: _settled(result).whenComplete(() => _purges.remove(purge)),
    );
    _purges.add(purge);
    return result;
  }

  /// Clears all members at once, then deletes everything Trooper has stored.
  Future<void> clear() async {
    // Starts first, so that whatever a listener stores from now on is kept.
    final purged = purge((key) => key.startsWith(QueryKey.storageRoot));
    _clearing = _settled(purged);
    _clearingMembers++;
    try {
      for (final member in _members.toList()) {
        try {
          member.clear();
        } catch (error, stackTrace) {
          Zone.current.handleUncaughtError(error, stackTrace);
        }
      }
    } finally {
      _clearingMembers--;
      _clearing = null;
    }
    try {
      await purged;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        TrooperStorageException(
          'Could not delete everything from the storage. Call clear() again',
          error: error,
        ),
        stackTrace,
      );
    }
  }

  /// Calls [onClear] with [member] on [clear], until [detach]. Does nothing if
  /// [member] is attached already.
  ///
  /// Keeps [member] only weakly, so [onClear] must not capture it.
  void attach<M extends Object>(M member, void Function(M member) onClear) {
    if (_memberOf[member] != null) return;
    final entry = _WeakMember<M>(WeakReference(member), onClear);
    _members.add(entry);
    _memberOf[member] = entry;
    _finalizer.attach(member, entry, detach: member);
  }

  /// Forgets [member].
  void detach(Object member) {
    _members.remove(_memberOf[member]);
    _memberOf[member] = null;
    _finalizer.detach(member);
  }

  /// How many members are attached.
  @visibleForTesting
  int get memberCount => _members.length;

  Future<void> _change(String key, Future<void> Function() operation) {
    final running = switch (_changes[key]) {
      final change? => [change],
      null => [
        for (final purge in _purges)
          if (purge.matches(key)) purge.done,
      ],
    };
    final result = running.isEmpty
        ? Future.sync(operation)
        : _orMaxWait(running).then((_) => operation());
    late final Future<void> settled;
    settled = _settled(result).whenComplete(() {
      if (identical(_changes[key], settled)) _changes.remove(key);
    });
    _changes[key] = settled;
    return result;
  }

  static Future<void> _orMaxWait(List<Future<void>> running) => Future.wait(
    running,
  ).then<void>((_) {}).timeout(_maxWait, onTimeout: () {});

  static Future<void> _settled(Future<void> operation) =>
      operation.then<void>((_) {}, onError: (_) {});
}

/// [done] never completes with an error.
typedef _Purge = ({bool Function(String key) matches, Future<void> done});

abstract interface class _Member {
  void clear();
}

final class _WeakMember<M extends Object> implements _Member {
  const _WeakMember(this._reference, this._onClear);

  final WeakReference<M> _reference;
  final void Function(M member) _onClear;

  @override
  void clear() {
    if (_reference.target case final member?) _onClear(member);
  }
}

/// The part of [_backend] whose keys start with [_prefix].
final class _StorageScope implements StorageBackend {
  _StorageScope(this._backend, this._prefix);

  final StorageBackend _backend;
  final String _prefix;

  @override
  Future<String?> read(String key) => _backend.read('$_prefix$key');

  @override
  Future<void> write(String key, String value) =>
      _backend.write('$_prefix$key', value);

  @override
  Future<String?> delete(String key) => _backend.delete('$_prefix$key');

  @override
  Future<Set<String>> getAllKeys() async => {
    for (final key in await _backend.getAllKeys())
      if (key.startsWith(_prefix)) key.substring(_prefix.length),
  };
}
