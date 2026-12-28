import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/core/eager_watch.dart';
import 'package:trooper/src/core/expiry_timer.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';
import 'package:trooper/src/pagination/page_source.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/clearable.dart';
import 'package:trooper/src/storage/storage_access.dart';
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
    implements Accessor<T, P>, Clearable {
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
       ) {
    joinStorage(sharedCache: cache);
    if (canExpire && (refetchLead != null || sideEffects?.onExpired != null)) {
      final timer = _expiryTimer = ExpiryTimer(_TrooperExpiry(this));
      streamController.onActivity = timer.update;
    }
  }

  ExpiryTimer<T>? _expiryTimer;
  bool _isPaused = false;

  /// Whether the data has a time to live at all.
  @internal
  bool get canExpire => true;

  /// How long before the end of its time to live watched data loads again.
  @internal
  Duration? get refetchLead => null;

  /// Loads visible data again that is about to expire.
  @internal
  void refetchExpiring() {}

  /// Hides visible data that has expired, if it is not wanted.
  @internal
  void hideExpired() {}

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

  @override
  void invalidate() {
    if (!isDisposed) purge();
  }

  /// Deletes the cached and persisted data and what is shown, without loading
  /// it again.
  @override
  void clear() {
    if (isDisposed) return;
    streamController.notifyCleared();
    purge();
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
      streamController.reset();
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
    _isPaused = true;
    _expiryTimer?.update();
    // Others may use a cache that was passed in.
    if (_ownsCache) cache.pause();
  }

  @override
  FutureOr<void> resume() {
    if (isDisposed) return null;
    if (_ownsCache) cache.resume();
    _isPaused = false;
    _expiryTimer?.catchUp();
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
    leaveStorage();
    await streamController.dispose();
    if (_ownsQueryQueue) {
      await queryQueue.dispose();
    }
    if (_ownsCache) {
      await cache.dispose();
    }
  }
}

/// The visible data of a [Trooper] at the end of its time to live.
final class _TrooperExpiry<T, P extends Parameter> implements ExpiryTarget<T> {
  const _TrooperExpiry(this._trooper);
  final Trooper<T, P> _trooper;

  @override
  Duration? get refetchLead => _trooper.refetchLead;

  @override
  StatefulData<T> get state => _trooper.streamController.currentState;

  @override
  bool get isWatched =>
      !_trooper._isPaused && _trooper.streamController.hasListeners;

  @override
  void refetch() => _trooper.refetchExpiring();

  @override
  void hideExpired() => _trooper.hideExpired();

  @override
  void onExpired(T data) {
    final parameter = _trooper.lastParam;
    if (parameter == null) return;
    _trooper.runSideEffect(
      () => _trooper.sideEffects?.onExpired?.call(data, parameter),
    );
  }
}

/// Concrete, read-only [Accessor] facade delegating to an underlying [Trooper].
class _BoundTrooperAccessor<T, P extends Parameter>
    implements Accessor<T, P>, PageSource<T, P> {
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

  PageSource<T, P>? get _pages => switch (_trooper) {
    final PageSource<T, P> pages => pages,
    _ => null,
  };

  @override
  bool get keepsStaleData => _pages?.keepsStaleData ?? true;

  @override
  Future<CacheEntry<T>?>? readKnown(P parameter) =>
      _pages?.readKnown(parameter);
}
