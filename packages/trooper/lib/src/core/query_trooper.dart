import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/codec/trooper_codec.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/query_engine.dart';
import 'package:trooper/src/core/trooper.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/key/query_key.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/stored_values.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/types/parameter.dart';

/// A query-based [Trooper] managing asynchronous data fetching, caching, and reactivity.
///
/// Features:
/// - **Request Coalescing**: Concurrent calls share a single network request.
/// - **Stale-While-Revalidate (SWR)**: Stale data is served immediately while revalidating in background.
/// - **L1 & L2 Caching**: In-memory caching with optional persistence via [TrooperConfig.storage] and [codec].
/// - **Reactive Stream**: Broadcasts [StatefulData] state transitions (`DataLoading`, `DataLoaded`, `DataRefreshing`, `DataError`).
///
/// ### Example:
/// ```dart
/// final userQuery = QueryTrooper<User, ({int id})>(
///   namespace: 'user',
///   fetch: (param) => fetchUserFromApi(param.id),
///   config: const TrooperConfig(timeToLive: Duration(minutes: 10)),
/// );
///
/// // Read with parameters:
/// final user = await userQuery.get((id: 42));
///
/// // Watch reactively:
/// userQuery.watch().listen((state) {
///   print(state);
/// });
/// ```
final class QueryTrooper<T, P extends Parameter> extends Trooper<T, P> {
  /// Creates a [QueryTrooper] with a standard fetch function.
  factory QueryTrooper({
    required String namespace,
    required Future<T> Function(P param) fetch,
    TrooperCodec<T>? codec,
    TrooperConfig? config,
    TrooperSideEffects<T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => QueryTrooper.cancellable(
    namespace: namespace,
    fetch: (param, _) => fetch(param),
    codec: codec,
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
    this.codec,
    super.config,
    super.sideEffects,
    super.cache,
    super.queryQueue,
    super.telemetry,
  });

  /// The underlying fetch function executed to retrieve data.
  final Future<T> Function(P param, TrooperCancelToken token) fetch;

  /// Optional codec used for serializing to / deserializing from [TrooperConfig.storage].
  final TrooperCodec<T>? codec;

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

  @override
  T set(T data, P parameter) {
    ensureNotDisposed('set');
    recordParam(parameter);
    _engine.set(_QueryRequest(this, parameter), data);
    return data;
  }

  /// Purges the cached and persisted data of this query.
  ///
  /// Requests in flight are cancelled. While someone listens to [stream], the
  /// query then loads again with [lastParam].
  @override
  void invalidate() {
    if (isDisposed) return;
    final parameter = lastParam;
    purge();
    if (parameter != null && streamController.hasListeners) {
      get(parameter).ignore();
    }
  }

  @internal
  @override
  void purge() {
    _engine.abandon();
    super.purge();
  }

  @override
  Future<void> dispose() {
    _engine.abandon();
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
}
