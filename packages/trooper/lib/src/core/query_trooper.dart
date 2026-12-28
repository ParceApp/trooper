import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/stale_policy.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/eager_watch.dart';
import 'package:trooper/src/core/query_engine.dart';
import 'package:trooper/src/core/trooper.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/pagination/page_source.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/types/parameter.dart';

/// A query-based [Trooper] managing asynchronous data fetching, caching, and reactivity.
///
/// Features:
/// - **Request Coalescing**: Concurrent calls share a single network request.
/// - **Stale-While-Revalidate (SWR)**: Stale data is served immediately while revalidating in background.
/// - **L1 & L2 Caching**: In-memory caching with optional persistence via [persist].
/// - **Reactive Stream**: Broadcasts [StatefulData] state transitions (`DataLoading`, `DataLoaded`, `DataRefreshing`, `DataError`).
///
/// All parameters share one state, and the newest replaces the others. Use
/// `KeyedQueryTrooper` for objects with an ID.
///
/// ### Example:
/// ```dart
/// final search = QueryTrooper<List<User>, ({String term})>(
///   namespace: 'user_search',
///   fetch: (param) => searchUsersInApi(param.term),
///   config: const TrooperConfig(timeToLive: Duration(minutes: 10)),
/// );
///
/// // Read with parameters:
/// final users = await search.get((term: 'dart'));
///
/// // Watch reactively:
/// search.watch().listen((state) {
///   print(state);
/// });
/// ```
final class QueryTrooper<T, P extends Parameter> extends Trooper<T, P>
    implements PageSource<T, P> {
  /// Creates a [QueryTrooper] with a standard fetch function.
  factory QueryTrooper({
    required String namespace,
    required Future<T> Function(P param) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    TrooperSideEffects<T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => QueryTrooper.cancellable(
    namespace: namespace,
    fetch: (param, _) => fetch(param),
    persist: persist,
    config: config,
    sideEffects: sideEffects,
    cache: cache,
    queryQueue: queryQueue,
    telemetry: telemetry,
  );

  /// Creates a [QueryTrooper] with cooperative cancellation support via [TrooperCancelToken].
  QueryTrooper.cancellable({
    required super.namespace,
    required this.fetch,
    Persistence<T> this.persist = Persistence.none,
    super.config,
    super.sideEffects,
    super.cache,
    super.queryQueue,
    super.telemetry,
  });

  /// The underlying fetch function executed to retrieve data.
  final Future<T> Function(P param, TrooperCancelToken token) fetch;

  @internal
  @override
  final PersistenceOf<Function> persist;

  /// The codec of [persist], or `null` if the data is not persisted.
  @internal
  late final TrooperCodec<T>? codec = persist.codecFor<T>();

  late final QueryEngine<T> _engine = QueryEngine<T>(
    config: config,
    cache: cache,
    queue: queryQueue,
    telemetry: telemetry,
    stored: StoredValues<T>(this, codec),
  );

  @override
  Future<T> get(P parameter, {bool forceRefresh = false}) async {
    ensureNotDisposed('get');
    final parameterChanged = isParamChanged(parameter);
    recordParam(parameter);
    return _engine.get(
      _QueryRequest(this, parameter),
      forceRefresh: forceRefresh,
      parameterChanged: parameterChanged,
    );
  }

  @internal
  @override
  bool get keepsStaleData => _engine.keepsStaleData;

  @internal
  @override
  Future<CacheEntry<T>?>? readKnown(P parameter) =>
      _engine.readKnown(buildQueryKey(parameter));

  /// Shows [data] as the result for [parameter], stores it like loaded data
  /// and returns it, for example for an optimistic update.
  T set(T data, P parameter) {
    ensureNotDisposed('set');
    recordParam(parameter);
    _engine.set(_QueryRequest(this, parameter), data);
    return data;
  }

  /// Drops the cached and persisted data of this query and cancels requests in
  /// flight.
  ///
  /// While someone listens to [stream], the query loads again with [lastParam].
  /// The old data stays visible as [DataRefreshing] until then, unless the
  /// [TrooperConfig.stalePolicy] discards stale data.
  @override
  void invalidate() {
    if (isDisposed) return;
    final parameter = lastParam;
    if (parameter == null || !streamController.hasListeners) return purge();
    purge(
      keepState: config.stalePolicy == StalePolicy.keepStaleWhileRevalidate,
    );
    _reload(parameter);
  }

  P? _pendingReload;

  /// Loads [parameter] again, once for all invalidations of the same moment.
  void _reload(P parameter) {
    _engine.showReloading(_QueryRequest(this, parameter));
    final isScheduled = _pendingReload != null;
    _pendingReload = parameter;
    if (isScheduled) return;
    scheduleMicrotask(() {
      final parameter = _pendingReload;
      _pendingReload = null;
      if (isDisposed || parameter == null) return;
      // Someone may have asked for other data meanwhile.
      if (parameter != (lastParam ?? parameter)) return;
      recordParam(parameter);
      _engine
          .get(
            _QueryRequest(this, parameter),
            forceRefresh: false,
            parameterChanged: false,
            readsStorage: false,
          )
          .ignore();
    });
  }

  @override
  void clear() {
    _pendingReload = null;
    super.clear();
  }

  @internal
  @override
  void purge({bool keepState = false}) {
    _engine.abandon();
    super.purge(keepState: keepState);
  }

  /// Resumes the cache and loads outdated data again if someone watches it, see
  /// [TrooperConfig.refetchOnResume].
  @override
  FutureOr<void> resume() {
    super.resume();
    if (config.refetchOnResume) _loadIfOutdated();
  }

  /// Loads again after an error, or if watched data is outdated, see
  /// [TrooperConfig.refetchOnReconnect].
  @override
  FutureOr<void> recover() {
    super.recover();
    if (config.refetchOnReconnect) _loadIfOutdated();
  }

  @internal
  @override
  Duration? get refetchLead => config.refetchBeforeExpiry;

  @internal
  @override
  void refetchExpiring() {
    final parameter = lastParam;
    if (parameter != null) {
      _engine.refetchVisible(_QueryRequest(this, parameter));
    }
  }

  @internal
  @override
  void hideExpired() {
    final parameter = lastParam;
    if (parameter != null) _engine.hideStale(_QueryRequest(this, parameter));
  }

  void _loadIfOutdated() {
    final parameter = lastParam;
    if (isDisposed || parameter == null || !streamController.hasListeners) {
      return;
    }
    if (isOutdated(current())) get(parameter).ignore();
  }

  @override
  Future<void> dispose() {
    _engine.dispose();
    return super.dispose();
  }
}

/// One read of a [QueryTrooper] with a fixed parameter.
final class _QueryRequest<T, P extends Parameter> implements QueryRequest<T> {
  _QueryRequest(this._trooper, this._parameter);

  final QueryTrooper<T, P> _trooper;
  final P _parameter;

  @override
  late final QueryKey key = _trooper.buildQueryKey(_parameter);

  @override
  bool get isActive => !_trooper.isParamChanged(_parameter);

  @override
  StatefulData<T> get state => _trooper.streamController.currentState;

  @override
  set state(StatefulData<T> value) => _trooper.streamController.emit(value);

  @override
  Future<T> fetch(TrooperCancelToken token) =>
      _trooper.fetch(_parameter, token);

  @override
  FutureOr<T> transform(T data) {
    final transform = _trooper.sideEffects?.transformRequestResult;
    return transform == null ? data : transform(data, _parameter);
  }

  @override
  void onStarted() => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onRequestStarted?.call(_parameter),
  );

  @override
  void onData(T data) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onData?.call(data, _parameter),
  );

  @override
  void onError(Object error, StackTrace stackTrace) => _trooper.runSideEffect(
    () => _trooper.sideEffects?.onError?.call(error, stackTrace, _parameter),
  );

  @override
  void onFetchEnded() {}
}
