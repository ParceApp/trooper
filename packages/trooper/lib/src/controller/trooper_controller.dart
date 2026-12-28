import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/storage/cache_store.dart';
import 'package:trooper/src/storage/clearable.dart';
import 'package:trooper/src/storage/invalidatable.dart';
import 'package:trooper/src/storage/persistence.dart';
import 'package:trooper/src/storage/shared_storage.dart';
import 'package:trooper/src/storage/storage_access.dart';
import 'package:trooper/src/storage/storage_backend.dart';
import 'package:trooper/src/concurrency/cancel_token.dart';
import 'package:trooper/src/concurrency/mutation_queue.dart';
import 'package:trooper/src/concurrency/query_queue.dart';
import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/core/keyed_local_trooper.dart';
import 'package:trooper/src/core/keyed_stream_trooper.dart';
import 'package:trooper/src/core/keyed_query_trooper.dart';
import 'package:trooper/src/core/keyed_trooper.dart';
import 'package:trooper/src/core/local_trooper.dart';
import 'package:trooper/src/core/stream_trooper.dart';
import 'package:trooper/src/core/trooper_mutation.dart';
import 'package:trooper/src/core/query_trooper.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/pagination/load_more.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/telemetry/telemetry_hub.dart';
import 'package:trooper/src/effects/trooper_side_effects.dart';
import 'package:trooper/src/effects/trooper_keyed_side_effects.dart';
import 'package:trooper/src/effects/trooper_mutation_side_effects.dart';

/// Base class for business logic components, view models, and feature controllers.
///
/// [TrooperController] orchestrates a collection of managed [LifecycleAware] and [Invalidatable]
/// troopers, queries, streams, and mutations.
///
/// ### Core Responsibilities:
/// - **Declarative Field Declaration**: Fields can be declared directly at the attribute level
///   using `late final courses = query(...)` without requiring constructor assignment boilerplate.
/// - **Factory Builders**: Conveniently build [query], [cancellableQuery], [keyedQuery],
///   [cancellableKeyedQuery], [stream], [keyedStream], [local], [keyedLocal],
///   [keyedLocalBuilder], [mutation], [cancellableMutation] and [loadMore]
///   instances with shared defaults.
/// - **Lifecycle Propagation & Hooks**: Propagates [initialize], [pause], [resume], [recover],
///   [didChangeDependencies], and [dispose] to all registered child troopers and [extraLifecycleChildren].
///   These drivers are not overridable; override the matching hook instead:
///   [onInit], [onPause], [onResume], [onRecover], [onDependenciesChanged] or
///   [onDispose]. Each hook runs before the children (on [dispose]: before
///   the children are disposed).
/// - **Hierarchical Invalidation**: Implements [Invalidatable]. Calling [invalidate] or [clear]
///   invalidates all managed troopers and [extraInvalidatables] at once (ideal target for
///   `invalidateOnSuccess: \[this\]`).
///
/// ### Example:
/// ```dart
/// class CourseController extends TrooperController {
///   CourseController({super.defaultConfig});
///
///   // Directly declared as attributes with `late final` (lazy, zero-boilerplate):
///   late final courses = query<List<String>, ()>(
///     namespace: 'courses',
///     fetch: (param) => api.getCourses(),
///   );
///
///   late final addCourse = mutation<String, ({String title})>(
///     namespace: 'addCourse',
///     action: (param) => api.createCourse(param.title),
///     invalidateOnSuccess: [this], // invalidates all troopers in this controller
///   );
/// }
/// ```
///
/// ### Extending
/// Extend this class; do not `implements` it. Implementing it is not
/// supported, and new members can be added in minor releases.
abstract class TrooperController
    with LifecycleAware
    implements Invalidatable, Clearable {
  /// Creates a [TrooperController] with optional shared default configuration.
  TrooperController({
    this.defaultConfig,
    this.defaultCache,
    this.defaultTelemetry,
    this.defaultQueryQueue,
    this.defaultMutationQueue,
    this.clearWith,
  }) {
    if (clearWith case final storage?) {
      final shared = SharedStorage.of(storage)
        ..attach(this, (controller) => controller._clearUnpersisted());
      if (defaultCache case final cache?) {
        shared.attach(cache, (cache) => cache.clear());
      }
    }
  }

  /// Default configuration used by child troopers unless explicitly overridden.
  final TrooperConfig? defaultConfig;

  /// Default cache store shared by child troopers, not disposed with this
  /// controller.
  final CacheStore? defaultCache;

  /// Default telemetry hub shared by child troopers.
  final TelemetryHub? defaultTelemetry;

  /// Default request orchestrator shared by child troopers.
  final TrooperQueryQueue? defaultQueryQueue;

  /// Default mutation queue shared by child mutations.
  final TrooperMutationQueue? defaultMutationQueue;

  /// The storage whose `clear()` also clears the troopers of this controller
  /// that have no `persist:`.
  ///
  /// Those have no storage, so without this they keep their data in memory when
  /// `storage.clear()` deletes everything on logout. Troopers with `persist:`
  /// always follow their own storage. Applies to nested controllers as well,
  /// unless they set their own.
  ///
  /// ```dart
  /// class ShopController extends TrooperController {
  ///   ShopController(this.storage) : super(clearWith: storage);
  ///
  ///   final StorageBackend storage;
  /// }
  /// ```
  final StorageBackend? clearWith;

  final Set<LifecycleAware> _managedChildren = {};
  final Set<Invalidatable> _managedInvalidatables = {};
  bool _isDisposed = false;

  /// The running or finished [initialize].
  Future<void>? _initialization;
  bool _isInitialized = false;

  /// What the last call of [pause] or [resume] asked for.
  bool _isPaused = false;

  /// Whether this controller has been disposed.
  bool get isDisposed => _isDisposed;

  /// Total number of currently managed child components.
  int get managedCount => _managedChildren.length;

  /// Unmodifiable view of all managed [LifecycleAware] child components.
  List<LifecycleAware> get managedChildren =>
      List.unmodifiable(_managedChildren);

  /// Unmodifiable view of all managed [Invalidatable] child components.
  List<Invalidatable> get managedInvalidatables =>
      List.unmodifiable(_managedInvalidatables);

  /// Additional [Invalidatable] targets to invalidate when [invalidate] or [clear] is called.
  ///
  /// Override this getter to declaratively link external services, repositories,
  /// or sibling controllers to this controller's invalidation cascade.
  ///
  /// ```dart
  /// class DashboardController extends TrooperController {
  ///   DashboardController(this.authController);
  ///   final Invalidatable authController;
  ///
  ///   @override
  ///   List<Invalidatable> get extraInvalidatables => [authController];
  /// }
  /// ```
  List<Invalidatable> get extraInvalidatables => const [];

  /// Additional [LifecycleAware] components to include in lifecycle orchestration.
  ///
  /// Override this getter to declaratively link external background services,
  /// sockets, or pollers to this controller's lifecycle events ([initialize], [pause],
  /// [resume], [recover], [didChangeDependencies], [dispose]).
  ///
  /// ```dart
  /// class FeedController extends TrooperController {
  ///   FeedController(this.service);
  ///   final LifecycleAware service;
  ///
  ///   @override
  ///   List<LifecycleAware> get extraLifecycleChildren => [service];
  /// }
  /// ```
  List<LifecycleAware> get extraLifecycleChildren => const [];

  /// Hook called at the start of [initialize].
  ///
  /// Override to perform asynchronous bootstrapping (e.g. prefetching data,
  /// warming up caches, or establishing connections).
  ///
  /// ```dart
  /// @override
  /// Future<void> onInit() async {
  ///   // Bootstrap controller resources
  /// }
  /// ```
  @protected
  FutureOr<void> onInit() {}

  /// Hook called at the start of [pause].
  @protected
  FutureOr<void> onPause() {}

  /// Hook called at the start of [resume].
  @protected
  FutureOr<void> onResume() {}

  /// Hook called at the start of [recover].
  @protected
  FutureOr<void> onRecover() {}

  /// Hook called at the start of [didChangeDependencies].
  @protected
  FutureOr<void> onDependenciesChanged() {}

  /// Hook called at the start of [dispose], before managed children are disposed.
  ///
  /// ```dart
  /// @override
  /// Future<void> onDispose() async {
  ///   // Clean up controller resources
  /// }
  /// ```
  @protected
  FutureOr<void> onDispose() {}

  /// Manages an existing [child], tracking its lifecycle and invalidation.
  /// If [child] is a [LifecycleAware] or [Invalidatable], it will be automatically disposed and invalidated
  /// when this controller is disposed or invalidated.
  /// If [child] is **not** a [LifecycleAware] or [Invalidatable], it will be ignored for lifecycle and invalidation purposes.
  ///
  /// Returns the passed [child] for chained assignment.
  T manage<T extends Object>(T child) {
    if (_isDisposed) {
      throw StateError(
        'Cannot register child to an already disposed TrooperController.',
      );
    }
    if (child is LifecycleAware && _managedChildren.add(child)) {
      if (_isInitialized) {
        // Used for the first time after initialize(), e.g. a `late final`.
        // Deferred, because this controller may still be building the field.
        scheduleMicrotask(() async {
          if (!_isDisposed) await child.initialize();
        });
      }
    }
    if (child is Invalidatable) _managedInvalidatables.add(child);
    return child;
  }

  /// Manages a batch of [children], tracking their lifecycle and invalidation.
  /// If a [child] is a [LifecycleAware] or [Invalidatable], it will be automatically disposed and invalidated
  /// when this controller is disposed or invalidated.
  /// If a [child] is **not** a [LifecycleAware] or [Invalidatable], it will be ignored for lifecycle and invalidation purposes.
  void manageAll(Iterable<Object> children) => children.forEach(manage);

  /// Unregisters a previously managed [child] without disposing it.
  bool unregister(Object child) {
    var removed = false;
    if (child is LifecycleAware) {
      removed = _managedChildren.remove(child) || removed;
    }
    if (child is Invalidatable) {
      removed = _managedInvalidatables.remove(child) || removed;
    }
    return removed;
  }

  TrooperConfig _resolveConfig(TrooperConfig? config) =>
      config ?? defaultConfig ?? TrooperConfig.defaultConfig;

  /// Creates and registers a new [QueryTrooper] managed by this controller.
  ///
  /// Shares [defaultCache], [defaultQueryQueue], and [defaultTelemetry] with the controller
  /// unless explicitly overridden. Disposing the query individually will not dispose
  /// shared controller services.
  ///
  /// ```dart
  /// class UserController extends TrooperController {
  ///   late final search = query<List<User>, ({String term})>(
  ///     namespace: 'user_search',
  ///     fetch: (param) => api.searchUsers(param.term),
  ///   );
  /// }
  /// ```
  QueryTrooper<T, P> query<T, P extends Record>({
    required String namespace,
    required Future<T> Function(P param) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    TrooperSideEffects<T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => manage(
    QueryTrooper<T, P>(
      namespace: namespace,
      fetch: fetch,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  /// Like [query], but [fetch] receives a [TrooperCancelToken] that is
  /// cancelled when the request is superseded, invalidated or disposed.
  ///
  /// ```dart
  /// class SearchController extends TrooperController {
  ///   late final results = cancellableQuery<List<String>, ({String term})>(
  ///     namespace: 'search',
  ///     fetch: (param, token) => api.search(param.term, cancelToken: token),
  ///   );
  /// }
  /// ```
  QueryTrooper<T, P> cancellableQuery<T, P extends Record>({
    required String namespace,
    required Future<T> Function(P param, TrooperCancelToken token) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    TrooperSideEffects<T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => manage(
    QueryTrooper<T, P>.cancellable(
      namespace: namespace,
      fetch: fetch,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  /// Creates and registers a new [KeyedQueryTrooper] managed by this controller.
  ///
  /// [K] is the key of an entry, [T] its data and [P] the parameter record,
  /// `()` if there is none. Shares [defaultCache], [defaultQueryQueue],
  /// and [defaultTelemetry] with the controller unless overridden.
  ///
  /// ```dart
  /// class PostController extends TrooperController {
  ///   late final post = keyedQuery<int, String, ()>(
  ///     namespace: 'post',
  ///     fetch: (id, _) async => 'Post #$id',
  ///   );
  /// }
  /// ```
  KeyedQueryTrooper<K, T, P> keyedQuery<K extends Object, T, P extends Record>({
    required String namespace,
    required Future<T> Function(K key, P param) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool releaseUnwatchedKeys = false,
  }) => manage(
    KeyedQueryTrooper<K, T, P>(
      namespace: namespace,
      fetch: fetch,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
      releaseUnwatchedKeys: releaseUnwatchedKeys,
    ),
  );

  /// Like [keyedQuery], but [fetch] receives a [TrooperCancelToken] that is
  /// cancelled when the request is superseded, invalidated or disposed.
  KeyedQueryTrooper<K, T, P>
  cancellableKeyedQuery<K extends Object, T, P extends Record>({
    required String namespace,
    required Future<T> Function(K key, P param, TrooperCancelToken token) fetch,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool releaseUnwatchedKeys = false,
  }) => manage(
    KeyedQueryTrooper<K, T, P>.cancellable(
      namespace: namespace,
      fetch: fetch,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
      releaseUnwatchedKeys: releaseUnwatchedKeys,
    ),
  );

  /// Creates and registers a new [LoadMore] feed over an existing page query.
  ///
  /// The [source] query takes `({F filter, PP page})`, so all type arguments are
  /// inferred from it. The feed is disposed and invalidated with this controller.
  ///
  /// ```dart
  /// class ArticleController extends TrooperController {
  ///   late final _articlePage =
  ///       query<Page<Article>, ({({String category}) filter, int page})>(
  ///         namespace: 'articles',
  ///         fetch: (p) => api.getArticles(category: p.filter.category, page: p.page),
  ///         config: const TrooperConfig.noCache(),
  ///       );
  ///
  ///   late final articleFeed = loadMore(
  ///     source: _articlePage,
  ///     initialPageParam: 1,
  ///     nextPageParam: (last, all) => last.hasMore ? all.length + 1 : null,
  ///   );
  /// }
  /// ```
  LoadMore<TPage, F, PP> loadMore<TPage, F extends Record, PP extends Object>({
    required Accessor<TPage, ({F filter, PP page})> source,
    required PP initialPageParam,
    required PP? Function(TPage lastPage, List<TPage> allPages) nextPageParam,
  }) => manage(
    LoadMore<TPage, F, PP>(
      source: source,
      initialPageParam: initialPageParam,
      nextPageParam: nextPageParam,
    ),
  );

  /// Creates and registers a new [LocalTrooper] managed by this controller.
  ///
  /// Manages in-memory mutable local state with optional persistent backing.
  ///
  /// ```dart
  /// class SettingsController extends TrooperController {
  ///   late final theme = local<String>(
  ///     namespace: 'theme',
  ///     initialValue: 'system',
  ///   );
  /// }
  /// ```
  LocalTrooper<T> local<T>({
    required String namespace,
    required T initialValue,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    TrooperSideEffects<T, ()>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) {
    final trooper = LocalTrooper<T>(
      namespace: namespace,
      initialValue: initialValue,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
    );
    return manage(trooper);
  }

  /// Creates and registers a new [KeyedLocalTrooper] managed by this controller.
  ///
  /// Manages dynamic collections of in-memory mutable local state partitioned by key [K].
  ///
  /// ```dart
  /// class ChatController extends TrooperController {
  ///   late final drafts = keyedLocal<String, String>(
  ///     namespace: 'drafts',
  ///     initialValue: '',
  ///   );
  /// }
  /// ```
  KeyedLocalTrooper<K, T> keyedLocal<K extends Object, T>({
    required String namespace,
    required T initialValue,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, ()>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => manage(
    KeyedLocalTrooper<K, T>(
      namespace: namespace,
      initialValue: initialValue,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  /// Like [keyedLocal], but every key starts with its own value from
  /// [initialValueFactory].
  ///
  /// ```dart
  /// class CartController extends TrooperController {
  ///   late final quantities = keyedLocalBuilder<String, int>(
  ///     namespace: 'quantities',
  ///     initialValueFactory: (sku) => 1,
  ///   );
  /// }
  /// ```
  KeyedLocalTrooper<K, T> keyedLocalBuilder<K extends Object, T>({
    required String namespace,
    required T Function(K key) initialValueFactory,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, ()>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
  }) => manage(
    KeyedLocalTrooper<K, T>.builder(
      namespace: namespace,
      initialValueFactory: initialValueFactory,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  /// Creates and registers a new [StreamTrooper] managed by this controller.
  ///
  /// Connects to a continuous reactive data stream (e.g. WebSocket, broadcast channel).
  ///
  /// ```dart
  /// class PriceController extends TrooperController {
  ///   late final btcPrice = stream<double, ()>(
  ///     namespace: 'btc_price',
  ///     streamFactory: (_, _) => Stream.periodic(
  ///       const Duration(seconds: 1),
  ///       (i) => 50000.0 + i,
  ///     ),
  ///   );
  /// }
  /// ```
  StreamTrooper<T, P> stream<T, P extends Record>({
    required String namespace,
    required StreamFactory<T, P> streamFactory,
    FutureOr<void> Function(P parameter, TrooperCancelToken cancelToken)?
    onConnect,
    FutureOr<void> Function(P parameter)? onRefresh,
    FutureOr<void> Function()? onDisconnect,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    TrooperSideEffects<T, P>? sideEffects,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool keepAlive = false,
    bool autoConnect = false,
    StatefulData<T> initialState = const DataInitial(),
  }) {
    final trooper = StreamTrooper<T, P>(
      namespace: namespace,
      streamFactory: streamFactory,
      onConnect: onConnect,
      onRefresh: onRefresh,
      onDisconnect: onDisconnect,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
      keepAlive: keepAlive,
      autoConnect: autoConnect,
      initialState: initialState,
    );
    return manage(trooper);
  }

  /// Creates and registers a new [KeyedStreamTrooper] managed by this controller.
  ///
  /// Manages multi-channel stream upstreams partitioned by entity key [K].
  ///
  /// ```dart
  /// class RoomController extends TrooperController {
  ///   late final roomChat = keyedStream<String, String, ()>(
  ///     namespace: 'room_chat',
  ///     streamFactory: (roomId, _, _) => Stream.value('Joined $roomId'),
  ///   );
  /// }
  /// ```
  KeyedStreamTrooper<K, T, P>
  keyedStream<K extends Object, T, P extends Record>({
    required String namespace,
    required KeyedStreamFactory<K, T, P> streamFactory,
    FutureOr<void> Function(K key, P parameter, TrooperCancelToken cancelToken)?
    onConnect,
    FutureOr<void> Function(K key, P parameter)? onRefresh,
    FutureOr<void> Function(K key)? onDisconnect,
    Persistence<T> persist = Persistence.none,
    TrooperConfig? config,
    KeyedTrooperSideEffects<K, T, P>? sideEffects,
    bool keepAlive = false,
    CacheStore? cache,
    TrooperQueryQueue? queryQueue,
    TelemetryHub? telemetry,
    bool releaseUnwatchedKeys = false,
  }) {
    final trooper = KeyedStreamTrooper<K, T, P>(
      namespace: namespace,
      streamFactory: streamFactory,
      onConnect: onConnect,
      onRefresh: onRefresh,
      onDisconnect: onDisconnect,
      persist: persist,
      config: _resolveConfig(config),
      sideEffects: sideEffects,
      keepAlive: keepAlive,
      cache: cache ?? defaultCache,
      queryQueue: queryQueue ?? defaultQueryQueue,
      telemetry: telemetry ?? defaultTelemetry,
      releaseUnwatchedKeys: releaseUnwatchedKeys,
    );
    return manage(trooper);
  }

  /// Creates and registers a new [TrooperMutation] managed by this controller.
  ///
  /// Runs command-based mutations with sequential queueing and automatic invalidation.
  ///
  /// ```dart
  /// class ArticleController extends TrooperController {
  ///   late final createArticle = mutation<String, ({String title})>(
  ///     namespace: 'createArticle',
  ///     action: (param) async => 'Created ${param.title}',
  ///     invalidateOnSuccess: [this],
  ///   );
  /// }
  /// ```
  TrooperMutation<T, P> mutation<T, P extends Record>({
    required String namespace,
    required Future<T> Function(P param) action,
    List<Invalidatable>? invalidateOnSuccess,
    TrooperMutationSideEffects<T, P>? sideEffects,
    TrooperMutationQueue? queue,
    TelemetryHub? telemetry,
  }) => manage(
    TrooperMutation<T, P>(
      namespace: namespace,
      action: action,
      invalidateOnSuccess: invalidateOnSuccess,
      sideEffects: sideEffects,
      queue: queue ?? defaultMutationQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  /// Like [mutation], but [action] receives a [TrooperCancelToken] that is
  /// cancelled when the mutation is cancelled or disposed.
  TrooperMutation<T, P> cancellableMutation<T, P extends Record>({
    required String namespace,
    required Future<T> Function(P param, TrooperCancelToken token) action,
    List<Invalidatable>? invalidateOnSuccess,
    TrooperMutationSideEffects<T, P>? sideEffects,
    TrooperMutationQueue? queue,
    TelemetryHub? telemetry,
  }) => manage(
    TrooperMutation<T, P>.cancellable(
      namespace: namespace,
      action: action,
      invalidateOnSuccess: invalidateOnSuccess,
      sideEffects: sideEffects,
      queue: queue ?? defaultMutationQueue,
      telemetry: telemetry ?? defaultTelemetry,
    ),
  );

  // Both return copies: a `late final` trooper that is used for the first time
  // while the children are visited registers itself.
  List<LifecycleAware> _allLifecycleChildren() =>
      {..._managedChildren, ...extraLifecycleChildren}.toList();

  List<Invalidatable> _allInvalidatables() =>
      {..._managedInvalidatables, ...extraInvalidatables}.toList();

  /// Tells all managed troopers and [extraInvalidatables] that their data is out
  /// of date. What someone watches loads again.
  ///
  /// Local troopers keep their value, because it has no source to load it from.
  @override
  void invalidate() => _forEachInvalidatable((target) => target.invalidate());

  /// Deletes all data of the managed troopers without loading it again, e.g. on
  /// logout.
  ///
  /// Clears [defaultCache] and removes the persisted entries of every managed
  /// namespace, including those of earlier sessions. [extraInvalidatables] are
  /// cleared if they are [Clearable], else invalidated.
  ///
  /// A `late final` trooper that was not used yet is unknown to this
  /// controller. On logout, clear the storage as well: `storage.clear()` deletes
  /// what every trooper persisted, also in earlier sessions.
  @override
  void clear() {
    defaultCache?.clear();
    _forEachInvalidatable(_clearTarget);
  }

  /// Clears what does not follow a storage by itself, see [clearWith].
  void _clearUnpersisted() => _forEachInvalidatable((target) {
    if (_followsStorage(target)) return;
    if (target is TrooperController) {
      target._clearUnpersisted();
    } else {
      _clearTarget(target);
    }
  });

  static bool _followsStorage(Object target) => switch (target) {
    StorageAccess(:final persist) => persist.storage != null,
    LoadMore(:final source) => _followsStorage(source),
    TrooperController(:final clearWith) => clearWith != null,
    _ => false,
  };

  static void _clearTarget(Invalidatable target) {
    switch (target) {
      case KeyedTrooper():
        target.clear().ignore();
      case Clearable(:final clear):
        clear();
      default:
        target.invalidate();
    }
  }

  /// Runs [action] for every target, even if one of them throws.
  void _forEachInvalidatable(void Function(Invalidatable target) action) {
    for (final target in _allInvalidatables()) {
      try {
        action(target);
      } catch (error, stackTrace) {
        Zone.current.handleUncaughtError(error, stackTrace);
      }
    }
  }

  /// Runs [step] for all children one after another, including those that
  /// register meanwhile, and rethrows the first error at the end.
  ///
  /// Stops early once [isOutdated].
  Future<void> _visitChildren(
    FutureOr<void> Function(LifecycleAware child) step, {
    bool Function()? isOutdated,
  }) async {
    Object? firstError;
    StackTrace? firstStackTrace;
    final visited = <LifecycleAware>{};
    var next = _allLifecycleChildren();
    while (next.isNotEmpty) {
      for (final child in next) {
        if (_isDisposed || (isOutdated?.call() ?? false)) return;
        visited.add(child);
        try {
          final result = step(child);
          if (result is Future) await result;
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStackTrace ??= stackTrace;
        }
      }
      next = _allLifecycleChildren()..removeWhere(visited.contains);
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  /// Initializes this controller via [onInit], followed by all managed
  /// [LifecycleAware] child components and [extraLifecycleChildren].
  ///
  /// Runs once: further calls return the same future, unless it failed.
  /// Children that register later are initialized when they do.
  @override
  @nonVirtual
  Future<void> initialize() {
    if (_isDisposed) return Future.value();
    final running = _initialization;
    if (running != null) return running;
    final started = _initialization = _initialize();
    // Allows another attempt after a failure.
    started.then<void>((_) {}, onError: (_) => _initialization = null);
    return started;
  }

  Future<void> _initialize() async {
    final initResult = onInit();
    if (initResult is Future) await initResult;
    await _visitChildren((child) => child.initialize());
    _isInitialized = true;
  }

  /// Pauses this controller via [onPause], followed by all managed
  /// [LifecycleAware] child components and [extraLifecycleChildren].
  ///
  /// A [resume] that is called meanwhile ends it early.
  @override
  @nonVirtual
  Future<void> pause() async {
    if (_isDisposed) return;
    _isPaused = true;
    defaultCache?.pause();
    final pauseResult = onPause();
    if (pauseResult is Future) await pauseResult;
    await _visitChildren(
      (child) => child.pause(),
      isOutdated: () => !_isPaused,
    );
  }

  /// Resumes this controller via [onResume], followed by all managed
  /// [LifecycleAware] child components and [extraLifecycleChildren].
  ///
  /// A [pause] that is called meanwhile ends it early.
  @override
  @nonVirtual
  Future<void> resume() async {
    if (_isDisposed) return;
    _isPaused = false;
    final resumeResult = onResume();
    if (resumeResult is Future) await resumeResult;
    if (_isPaused || _isDisposed) return;
    defaultCache?.resume();
    await _visitChildren(
      (child) => child.resume(),
      isOutdated: () => _isPaused,
    );
  }

  /// Recovers this controller via [onRecover], followed by all managed
  /// [LifecycleAware] child components and [extraLifecycleChildren].
  @override
  @nonVirtual
  Future<void> recover() async {
    if (_isDisposed) return;
    final recoverResult = onRecover();
    if (recoverResult is Future) await recoverResult;
    await _visitChildren((child) => child.recover());
  }

  /// Propagates dependency changes via [onDependenciesChanged], followed by
  /// all managed [LifecycleAware] child components and [extraLifecycleChildren].
  @override
  @nonVirtual
  Future<void> didChangeDependencies() async {
    if (_isDisposed) return;
    final changeResult = onDependenciesChanged();
    if (changeResult is Future) await changeResult;
    await _visitChildren((child) => child.didChangeDependencies());
  }

  /// Disposes this controller via [onDispose], then disposes all managed
  /// children and [extraLifecycleChildren] in reverse registration order (LIFO),
  /// and cancels their requests.
  ///
  /// [defaultCache] and the default queues stay usable, because other
  /// controllers may share them. Whoever created them disposes them.
  @override
  @nonVirtual
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    if (clearWith case final storage?) SharedStorage.of(storage).detach(this);
    // Others may use it and must not depend on this controller to resume it.
    if (_isPaused) defaultCache?.resume();

    Object? firstError;
    StackTrace? firstStackTrace;

    try {
      final disposeResult = onDispose();
      if (disposeResult is Future) {
        await disposeResult;
      }
    } catch (e, st) {
      firstError ??= e;
      firstStackTrace ??= st;
    }

    final children = _allLifecycleChildren().reversed.toList();
    _managedChildren.clear();
    _managedInvalidatables.clear();

    // Started in order but not awaited one by one, so a child that never
    // finishes keeps neither its siblings nor the shared resources alive.
    await Future.wait([
      for (final child in children)
        Future.sync(child.dispose).catchError((Object e, StackTrace st) {
          firstError ??= e;
          firstStackTrace ??= st;
        }),
    ]);

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }

  /// Complete purge of all caches and managed state.
  /// Fancy alias for [clear].
  @pragma('vm:prefer-inline')
  void executeOrder66() => clear();
}
