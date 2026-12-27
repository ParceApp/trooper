import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/storage/storage_access.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/stream/stateful_stream_controller.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/telemetry/trooper_event.dart';
import 'package:trooper/types/parameter.dart';

/// Abstract base class for all single-resource troopers.
///
/// Implements [Accessor] and [LifecycleAware], managing:
/// - Reactive state broadcast through [stream].
/// - In-memory L1 cache through [cache].
/// - Concurrency, deduplication, and cancellation through [queryQueue].
/// - Diagnostic telemetry through [telemetry].
/// - Configuration parameters through [config].
abstract base class Trooper<T, P extends Parameter>
    with LifecycleAware, StorageAccess
    implements Accessor<T, P> {
  /// Creates a [Trooper] with the specified [namespace] and dependencies.
  ///
  /// [config] can be set if a custom [TrooperConfig] is desired; otherwise, the global default ([TrooperConfig.defaultConfig]) is used.
  /// In most of the use cases [cache], [queryQueue], and [telemetry] are provided by the framework, but they can be overridden for testing or advanced use cases.
  @internal
  Trooper({
    required this.namespace,
    this.sideEffects,
    TrooperConfig? config,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    StatefulData<T> initialState = const DataInitial(),
  }) : config = TrooperConfig.resolve(config),
       _ownsCache = (cache == null),
       _ownsQueryQueue = (queryQueue == null),
       cache = cache ?? CacheStore(),
       queryQueue = queryQueue ?? TrooperQueryQueue(),
       telemetry = telemetry ?? TelemetryHub.global,
       streamController = StatefulStreamController<T>(
         initialState: initialState,
       );

  final bool _ownsCache;
  final bool _ownsQueryQueue;

  /// Logical name of this query or resource family.
  @override
  final String namespace;

  /// Configuration defining TTL, stale policy, conflicts, retries and timeout.
  @override
  final TrooperConfig config;

  /// Optional side-effect callbacks for lifecycle hooks.
  final TrooperSideEffects<T, P>? sideEffects;

  /// In-memory L1 cache store.
  final CacheStore cache;

  /// Concurrency and request queue.
  final TrooperQueryQueue queryQueue;

  /// Telemetry hub for diagnostic events.
  @override
  final TelemetryHub telemetry;

  /// Replay-enabled stateful stream controller.
  @internal
  final StatefulStreamController<T> streamController;

  /// The underlying [StatefulStream] emitting [StatefulData] transitions.
  @override
  StatefulStream<T> get stream => streamController.stream;

  P? _lastParam;
  bool _isDisposed = false;

  /// Whether this trooper has been disposed.
  bool get isDisposed => _isDisposed;

  /// The parameter used for the most recent operation, or `null` if none has been provided yet.
  P? get lastParam => _lastParam;

  /// Throws a [StateError] naming [operation] if this trooper has been
  /// disposed (see [LifecycleAware.dispose]).
  @internal
  void ensureNotDisposed(String operation) {
    if (_isDisposed) {
      throw StateError(
        'Cannot call $operation() on disposed $runtimeType "$namespace".',
      );
    }
  }

  /// Records the last executed parameter.
  @internal
  void recordParam(P parameter) {
    _lastParam = parameter;
  }

  /// Builds the unique [QueryKey] for this trooper.
  @internal
  QueryKey buildQueryKey(P parameter) => QueryKey(namespace, parameter);

  /// Returns `true` if [parameter] differs from the last used parameter.
  @internal
  bool isParamChanged(P parameter) {
    if (_lastParam == null) return false;
    return parameter != _lastParam;
  }

  /// Executes a side-effect callback without letting its failure break the
  /// request.
  ///
  /// A synchronous or asynchronous failure is reported to the current [Zone]
  /// as an uncaught error (like a failing stream listener), so it reaches
  /// `runZonedGuarded`, `PlatformDispatcher.onError` or a crash reporter.
  @internal
  void runSideEffect(FutureOr<void> Function()? callback) {
    if (callback == null) return;
    try {
      final result = callback();
      if (result is Future) {
        unawaited(result);
      }
    } catch (error, stackTrace) {
      Zone.current.handleUncaughtError(error, stackTrace);
    }
  }

  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) {
    ensureNotDisposed('watch');
    if (eager && initialParameter != null) {
      if (isParamChanged(initialParameter) ||
          needsLoad(
            current(),
            isWatched: streamController.hasListeners,
            config: config,
            isStale: () => cache.isStale(buildQueryKey(initialParameter)),
          )) {
        get(initialParameter).ignore();
      }
    }
    return streamController.stream;
  }

  @override
  StatefulData<T> current() => streamController.currentState;

  @override
  T? currentData() => streamController.currentData;

  /// Manually sets data in cache and emits [DataLoaded], returning the set [data].
  ///
  /// Useful internally for optimistic updates, cache seeding, or tests.
  T set(T data, P parameter) {
    ensureNotDisposed('set');
    recordParam(parameter);
    final key = buildQueryKey(parameter);

    if (config.hasCache) {
      cache.put(
        key,
        data,
        timeToLive: config.timeToLive,
        source: DataSource.local,
      );
    }
    final entry = config.hasCache ? cache.getEntry<T>(key) : null;
    streamController.emitData(data, metadata: entry?.metadata);

    if (telemetry.hasListeners) {
      telemetry.emit(DataSetEvent(key, source: DataSource.local));
    }
    runSideEffect(() => sideEffects?.onData?.call(data, parameter));

    return data;
  }

  @override
  void invalidate() {
    if (!isDisposed) purge();
  }

  /// Drops all cached and persisted data without loading it again.
  ///
  /// With [keepState] the visible state stays until a reload replaces it.
  @internal
  void purge({bool keepState = false}) {
    queryQueue.cancelNamespace(namespace);
    cache.removeName(namespace);
    purgeStorage();
    if (keepState) {
      streamController.notifyInvalidated();
    } else {
      _lastParam = null;
      streamController.emitInitial();
    }
    if (telemetry.hasListeners) {
      telemetry.emit(CacheInvalidatedEvent(QueryKey(namespace, const ())));
    }
  }

  @override
  Future<T> refresh(P parameter) => get(parameter, forceRefresh: true);

  @override
  void trigger(P parameter, {bool forceRefresh = false}) {
    ensureNotDisposed('trigger');
    get(parameter, forceRefresh: forceRefresh).ignore();
  }

  @override
  void pause() {
    if (isDisposed) return;
    cache.pause();
  }

  @override
  FutureOr<void> resume() {
    if (isDisposed) return null;
    cache.resume();
  }

  /// Recovers the trooper state by re-fetching if currently in an error state.
  @override
  FutureOr<void> recover() {
    if (isDisposed) return null;
    final param = _lastParam;
    if (streamController.isError && param != null) {
      refresh(param).ignore();
    }
  }

  /// Reacts to dependency/environment changes by purging cached data,
  /// cancelling in-flight requests, and re-fetching if active listeners exist.
  @override
  FutureOr<void> didChangeDependencies() {
    if (isDisposed) return null;
    final param = _lastParam;
    purge();
    if (config.refreshAfterChangeDependencies &&
        streamController.hasListeners &&
        param != null) {
      refresh(param).ignore();
    }
  }

  /// Returns a read-only [Accessor] facade over this trooper.
  ///
  /// Prevents consumers from calling mutating methods or accessing internal state directly.
  late final Accessor<T, P> accessor = _BoundTrooperAccessor<T, P>(this);

  /// Closes stream controllers, timers, and any resources owned by this trooper.
  @override
  @mustCallSuper
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    // A shared queue lives on, so end this trooper's requests and retries.
    queryQueue.cancelNamespace(namespace, reason: '"$namespace" was disposed');
    await streamController.dispose();
    if (_ownsQueryQueue) {
      await queryQueue.dispose();
    }
    if (_ownsCache) {
      await cache.dispose();
    }
  }
}

/// Concrete, read-only [Accessor] facade delegating to an underlying [Trooper].
class _BoundTrooperAccessor<T, P extends Parameter> implements Accessor<T, P> {
  const _BoundTrooperAccessor(this._trooper);
  final Trooper<T, P> _trooper;

  @override
  StatefulStream<T> get stream => _trooper.stream;

  @override
  StatefulStream<T> watch({P? initialParameter, bool eager = false}) =>
      _trooper.watch(initialParameter: initialParameter, eager: eager);

  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) =>
      _trooper.get(parameter, forceRefresh: forceRefresh);

  @override
  Future<T> refresh(P parameter) => _trooper.refresh(parameter);

  @override
  void trigger(P parameter, {bool forceRefresh = false}) =>
      _trooper.trigger(parameter, forceRefresh: forceRefresh);

  @override
  StatefulData<T> current() => _trooper.current();

  @override
  T? currentData() => _trooper.currentData();

  @override
  void invalidate() => _trooper.invalidate();
}

/// Whether an eager watch has to load, given the visible [state].
///
/// While someone watches already, neither a failure nor a missing cache is a
/// reason: a widget that watches in its build method would load forever.
@internal
bool needsLoad(
  StatefulData<Object?> state, {
  required bool isWatched,
  required TrooperConfig config,
  required bool Function() isStale,
}) => switch (state) {
  DataInitial() => true,
  DataError() => !isWatched,
  _ => config.hasCache ? isStale() : !isWatched,
};
