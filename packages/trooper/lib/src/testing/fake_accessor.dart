import 'dart:async';

import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/keyed_accessor.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/types/parameter.dart';

/// An [Accessor] for tests whose states the test decides.
///
/// Like a real one it replays the current state to new listeners. It never
/// loads anything: [get] and [refresh] return the current data, or fail with
/// the current error. After [close] it throws, like a disposed trooper.
///
/// ```dart
/// final profile = FakeAccessor<User, ()>();
/// await tester.pumpWidget(ProfilePage(profile: profile));
///
/// profile.emitData(const User('Ada'));
/// await tester.pump();
/// expect(find.text('Ada'), findsOneWidget);
/// ```
final class FakeAccessor<T, P extends Parameter> implements Accessor<T, P> {
  /// Creates a [FakeAccessor] with optional [initialData] or [initialState].
  ///
  /// [initialState] wins if both are given. For loaded data that is `null`,
  /// pass `initialState: DataLoaded(null)`.
  FakeAccessor({T? initialData, StatefulData<T>? initialState})
    : _state =
          initialState ??
          (initialData == null ? DataInitial<T>() : DataLoaded<T>(initialData));

  final StreamController<StatefulData<T>> _changes =
      StreamController<StatefulData<T>>.broadcast();
  StatefulData<T> _state;
  void Function()? _onChanged;

  /// How often [get] was called.
  int getCount = 0;

  /// How often [refresh] was called.
  int refreshCount = 0;

  /// How often [trigger] was called.
  int triggerCount = 0;

  /// How often [invalidate] was called.
  int invalidateCount = 0;

  /// How often [watch] was called.
  int watchCount = 0;

  /// The parameter of the last [get], [refresh], [trigger] or eager [watch].
  P? lastParameter;

  /// Whether [close] was called.
  bool get isClosed => _changes.isClosed;

  /// Whether someone listens to the state.
  bool get hasListeners => _changes.hasListener;

  @override
  late final StatefulStream<T> stream = StatefulStream<T>(
    Stream<StatefulData<T>>.multi((listener) {
      listener.addSync(_state);
      final subscription = _changes.stream.listen(
        listener.add,
        onError: listener.addError,
        onDone: listener.close,
      );
      listener.onCancel = subscription.cancel;
    }, isBroadcast: true),
    currentStateProvider: () => _state,
    rawBroadcastStream: _changes.stream,
  );

  @override
  StatefulData<T> current() => _state;

  @override
  T? currentData() => _state.dataOrNull;

  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) {
    _ensureOpen('watch');
    watchCount++;
    if (eager && initialParameter != null) lastParameter = initialParameter;
    return stream;
  }

  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) async {
    _ensureOpen('get');
    getCount++;
    lastParameter = parameter;
    return _currentResult('get');
  }

  @override
  Future<T> refresh(P parameter) async {
    _ensureOpen('refresh');
    refreshCount++;
    lastParameter = parameter;
    return _currentResult('refresh');
  }

  @override
  void trigger(P parameter, {bool forceRefresh = false}) {
    _ensureOpen('trigger');
    triggerCount++;
    lastParameter = parameter;
  }

  @override
  void invalidate() {
    if (isClosed) return;
    invalidateCount++;
    emitState(DataInitial<T>());
  }

  /// Shows [state] to all listeners.
  void emitState(StatefulData<T> state) {
    _state = state;
    if (isClosed) return;
    _changes.add(state);
    _onChanged?.call();
  }

  /// Shows [data] as [DataLoaded].
  void emitData(T data, {DataMetadata? metadata}) =>
      emitState(DataLoaded<T>(data, metadata: metadata));

  /// Shows [DataLoading].
  void emitLoading({double? progress}) =>
      emitState(DataLoading<T>(progress: progress));

  /// Shows [data] as [DataRefreshing].
  void emitRefreshing(T data, {double? progress, DataMetadata? metadata}) =>
      emitState(
        DataRefreshing<T>(data, progress: progress, metadata: metadata),
      );

  /// Shows [error] as [DataError].
  void emitError(Object error, {StackTrace? stackTrace, T? staleData}) =>
      emitState(
        DataError<T>(error, stackTrace: stackTrace, staleData: staleData),
      );

  /// Sends an error through the stream itself, which real troopers never do.
  void emitStreamError(Object error, {StackTrace? stackTrace}) {
    if (!isClosed) _changes.addError(error, stackTrace);
  }

  /// Ends the stream.
  ///
  /// Does not wait for listeners, because a paused one would block it forever.
  Future<void> close() async => _changes.close().ignore();

  T _currentResult(String operation) {
    switch (_state) {
      case DataLoaded<T>(:final data):
        return data;
      case DataError<T>(:final error, :final stackTrace):
        Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
      default:
        throw StateError(
          'FakeAccessor has no data for $operation(). Pass initialData or call '
          'emitData() first.',
        );
    }
  }

  void _ensureOpen(String operation) {
    if (isClosed) {
      throw StateError('Cannot call $operation() on a closed FakeAccessor.');
    }
  }
}

/// A [KeyedAccessor] for tests, made of one [FakeAccessor] per key.
///
/// ```dart
/// final users = FakeKeyedAccessor<int, User, ()>(initialData: {1: ada});
/// users[2].emitError(StateError('not found'));
/// ```
final class FakeKeyedAccessor<K extends Object, T, P extends Parameter>
    implements KeyedAccessor<K, T, P> {
  /// Creates a [FakeKeyedAccessor] with optional [initialData].
  FakeKeyedAccessor({Map<K, T> initialData = const {}}) {
    initialData.forEach((key, data) => this[key].emitData(data));
  }

  final Map<K, FakeAccessor<T, P>> _accessors = {};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// How often [invalidate] was called.
  int invalidateCount = 0;

  /// The accessor of [key], which is created on first use.
  @override
  FakeAccessor<T, P> operator [](K key) => _accessors.putIfAbsent(key, () {
    final accessor = FakeAccessor<T, P>();
    return accessor.._onChanged = () => _changes.add(null);
  });

  @override
  Map<K, StatefulData<T>> get currentStates => Map.unmodifiable({
    for (final MapEntry(:key, value: accessor) in _accessors.entries)
      if (!accessor.current().isInitial) key: accessor.current(),
  });

  @override
  Map<K, T> get currentDataMap => Map.unmodifiable({
    for (final MapEntry(:key, value: state) in currentStates.entries)
      if (state.isLoaded) key: state.dataOrNull as T,
  });

  @override
  Set<K> get activeKeys => currentStates.keys.toSet();

  @override
  int get count => activeKeys.length;

  @override
  Stream<Map<K, StatefulData<T>>> watchAll() => _follow(() => currentStates);

  @override
  Stream<Set<K>> watchKeys() => _follow(() => activeKeys);

  @override
  StatefulStream<Map<K, T>> get stream =>
      StatefulStream(_follow(current), currentStateProvider: current);

  @override
  StatefulStream<Map<K, T>> watch({()? initialParameter, bool eager = false}) =>
      stream;

  @override
  Future<Map<K, T>> get(() parameter, {bool forceRefresh = false}) async =>
      currentDataMap;

  @override
  Future<Map<K, T>> refresh(() parameter) async => currentDataMap;

  @override
  void trigger(() parameter, {bool forceRefresh = false}) {}

  @override
  StatefulData<Map<K, T>> current() {
    final data = currentDataMap;
    return data.isEmpty ? DataInitial<Map<K, T>>() : DataLoaded(data);
  }

  @override
  Map<K, T>? currentData() => current().dataOrNull;

  @override
  Future<Map<K, T>> getAll(
    Iterable<K> keys,
    P parameter, {
    bool forceRefresh = false,
  }) async => {
    for (final key in keys)
      key: await this[key].get(parameter, forceRefresh: forceRefresh),
  };

  @override
  Future<Map<K, T>> refreshKeys(Iterable<K> keys, P parameter) async => {
    for (final key in keys) key: await this[key].refresh(parameter),
  };

  @override
  void triggerKeys(Iterable<K> keys, P parameter, {bool forceRefresh = false}) {
    for (final key in keys) {
      this[key].trigger(parameter, forceRefresh: forceRefresh);
    }
  }

  @override
  void invalidateKey(K key) => this[key].invalidate();

  @override
  void invalidateKeys(Iterable<K> keys) => keys.forEach(invalidateKey);

  @override
  void invalidate() {
    invalidateCount++;
    invalidateKeys(_accessors.keys.toList());
  }

  /// Ends the streams of all keys.
  Future<void> close() async {
    for (final accessor in _accessors.values) {
      accessor.close().ignore();
    }
    _changes.close().ignore();
  }

  Stream<S> _follow<S>(S Function() read) => Stream<S>.multi((listener) {
    listener.addSync(read());
    final subscription = _changes.stream.listen(
      (_) => listener.add(read()),
      onDone: listener.close,
    );
    listener.onCancel = subscription.cancel;
  }, isBroadcast: true);
}
