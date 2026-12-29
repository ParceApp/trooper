---
name: trooper-reactive-data-flow
description: Guides implementing data sources, multi-tier caching, SWR (Stale-While-Revalidate), push streams, and mutations using the Trooper framework. Use when building repositories, remote/local queries, WebSocket streams, or managing reactive state with Trooper.
---

# Trooper Reactive Data-Flow Guide

`trooper` is an architectural blueprint and reactive data-flow framework for Dart 3.12+ applications. It provides deterministic caching, zero-flicker Stale-While-Revalidate (SWR), request coalescing, and structured lifecycle management.

## Contents
- [Core Philosophy](#core-philosophy)
- [State Model: `StatefulData<T>`](#state-model-statefuldatat)
- [Component Overview](#component-overview)
- [Working with Parameters (`P extends Parameter`)](#working-with-parameters-p-extends-parameter)
- [QueryTrooper & KeyedQueryTrooper](#querytrooper--keyedquerytrooper)
- [Pagination](#pagination)
- [LocalTrooper & KeyedLocalTrooper](#localtrooper--keyedlocaltrooper)
- [StreamTrooper & KeyedStreamTrooper](#streamtrooper--keyedstreamtrooper)
- [TrooperMutation](#troopermutation)
- [TrooperController & Architecture](#troopercontroller--architecture)
- [Critical Rules & Gotchas](#critical-rules--gotchas)
- [Step-by-Step Feature Workflow](#step-by-step-feature-workflow)
- [Production-Grade Code Examples](#production-grade-code-examples)

---

## Core Philosophy

1. **Separation of Concerns**: Data access, caching, and stream lifecycles belong inside Troopers, aggregated by `TrooperController`. Never place network requests, TTL timers, or caching logic inside UI widgets.
2. **Accessors over Raw Objects**: Components consume data via `Accessor<T, P>` or `KeyedAccessor<K, T, P>`, providing a clean read-only interface (`get`, `refresh`, `trigger`, `watch`, `current`, `currentData`).
3. **Zero-Flicker SWR**: `DataRefreshing<T>` extends `DataLoaded<T>`. When fresh data is being revalidated in the background, active UIs continue to render the stale cached data without jarring layout shifts or loading spinners.
4. **Deterministic Lifecycle**: All troopers implement `LifecycleAware` (`initialize`, `pause`, `resume`, `recover`, `dispose`). Parent controllers automatically propagate lifecycle transitions to their child troopers.

---

## State Model: `StatefulData<T>`

Trooper models state using an algebraic sealed class hierarchy:

```
                  StatefulData<T> (sealed)
                 /       |       \        \
       DataInitial   DataLoading  DataLoaded  DataError
                                      |
                                DataRefreshing
```

### Inspecting State via Pattern Matching
Always use Dart 3 switch expressions or pattern matching to render or process state:

```dart
final state = trooper.current();

final statusText = switch (state) {
  DataInitial() => 'Idle',
  DataLoading(:final progress) => 'Loading (${progress != null ? (progress * 100).toInt() : 0}%)',
  DataRefreshing(:final data) => 'Refreshing: $data',
  DataLoaded(:final data) => 'Loaded: $data',
  DataError(:final error, :final staleData) =>
    staleData != null ? 'Error ($error), showing cached: $staleData' : 'Failed: $error',
};
```

### Key Boolean Getters
- `state.isInitial`: `true` if untouched.
- `state.isLoading`: `true` during both cold fetch (`DataLoading`) and SWR (`DataRefreshing`).
- `state.isLoaded`: `true` if valid data is present (`DataLoaded` or `DataRefreshing`).
- `state.isRefreshing`: `true` specifically during background revalidation (`DataRefreshing`).
- `state.isError`: `true` if in error state (`DataError`).
- `state.dataOrNull`: Returns `T?` if loaded/refreshing, or stale data if present on error.

---

## Component Overview

| Component | Purpose | Key Capabilities |
|---|---|---|
| `QueryTrooper<T, P>` | Asynchronous data fetching | L1 memory cache, L2 disk cache, SWR, request coalescing |
| `KeyedQueryTrooper<K, T, P>` | Dynamic collection of queries by key `K` | Per-key state, batch operations (`getAll`, `getMany`), subscript operator `[key]` |
| `LocalTrooper<T>` | In-memory mutable state | Synchronous updates (`set`, `update`, `reset`), optional L2 persistence |
| `KeyedLocalTrooper<K, T>` | Keyed collection of local state | Per-key state, batch operations (`setAll`, `updateAll`, `resetKeys`, `getAll`) |
| `StreamTrooper<T, P>` | Push streams (WebSockets, SSE) | Lifecycle hooks (`onConnect`, `onDisconnect`, `onRefresh`), auto-disconnect |
| `KeyedStreamTrooper<K, T, P>` | Multi-channel push streams | Keyed channels, batch connections (`connectKeys`, `disconnectKeys`) |
| `TrooperMutation<T, P>` | Write operations / Commands | Strict FIFO queue, declarative invalidation (`invalidateOnSuccess`) |
| `TrooperController` | Module aggregator | Shared cache, query queue, telemetry, automatic child lifecycle propagation |

---

## Working with Parameters (`P extends Parameter`)

In Trooper, `Parameter` is a typedef for `Record`.

### Key or Parameter?
- A key says *which* object (user 1, user 2). Each key has its own state: `user[1]`.
- A parameter says *how* the API is asked (search term, language, page). All parameters share one state; the new value replaces the old one.
- Can two values be on screen at the same time? Use a key. IDs are practically always keys; never write `query<User, ({int id})>`.

### Parameterized Troopers (`P != ()`)
For queries that require arguments (e.g. `({String query, int page})`):
- `get(P parameter, {bool forceRefresh = false})` requires the parameter.
- `refresh(P parameter)` requires the parameter.
- `trigger(P parameter, {bool forceRefresh = false})` requires the parameter.
- `watch({P? initialParameter, bool eager = false})`: `initialParameter` is optional. If provided and `eager: true`, an initial fetch is triggered immediately.

### Parameterless Troopers (`P == ()`)
When no arguments are required, declare `P` as `()` and pass the empty record explicitly. There are no shorthand overloads; a missing parameter is a compile-time error:
- `await query.get(())`
- `await query.refresh(())`
- `query.trigger(())`
- `query.watch(initialParameter: (), eager: true)`
- `await keyed.getKey(42, ())`, `keyed.setKey(42, value, ())`
- Local state takes no parameter: `local.set(value)`, `drafts.setKey(42, value)`
- `await mutation(())`

### Synchronous Inspection (`current()` and `currentData()`)
`current()` and `currentData()` are **always parameterless**:
- `final state = query.current();` -> returns `StatefulData<T>`
- `final data = query.currentData();` -> returns `T?`
- On keyed troopers, inspect specific keys via `query.currentKey(key)` and `query.currentKeyData(key)`.

---

## QueryTrooper & KeyedQueryTrooper

### Creating a QueryTrooper
```dart
final search = QueryTrooper<List<User>, ({String term})>(
  namespace: 'user_search',
  fetch: (param) => api.searchUsers(param.term),
  config: const TrooperConfig(
    timeToLive: Duration(minutes: 15),
    stalePolicy: StalePolicy.keepStaleWhileRevalidate,
    conflictPolicy: QueryConflictPolicy.forward,
    deduplicate: true,
  ),
);
```

### Cooperative Cancellation
For long-running or cancellable HTTP requests (inside a controller: `cancellableQuery(...)`, `cancellableKeyedQuery(...)`, `cancellableMutation(...)`):
```dart
final searchTrooper = QueryTrooper<List<Item>, ({String query})>.cancellable(
  namespace: 'search',
  fetch: (param, token) async {
    final response = await httpClient.get('/search?q=${param.query}', cancelToken: token);
    token.throwIfCancelled();
    return parseItems(response);
  },
);
```

### KeyedQueryTrooper
Partition queries dynamically by entity key (e.g. user ID, product slug):
```dart
final productQuery = KeyedQueryTrooper<String, Product, ()>(
  namespace: 'products',
  fetch: (slug, _) => api.fetchProductBySlug(slug),
  config: const TrooperConfig(timeToLive: Duration(minutes: 30)),
);

// Access a single key as a standard Accessor<Product, ()>:
final laptopAccessor = productQuery['macbook-pro'];
final product = await laptopAccessor.get(());

// Batch operations:
final products = await productQuery.getAll(['macbook-pro', 'ipad-air'], const ());
```

---

## Pagination

Trooper supports two pagination styles: classic numbered pages and load more (infinite scroll).

### Classic Pages

Use a regular `query` with the page number in its parameter. `TrooperConfig.noCache()` fetches every page fresh. When users tap through pages quickly, the stream shows only the page they asked for last:

```dart
class ArticleController extends TrooperController {
  late final articlePage = query<Page<Article>, ({String category, int page})>(
    namespace: 'article_page',
    fetch: (p) => api.getArticles(category: p.category, page: p.page),
    config: const TrooperConfig.noCache(),
  );
}

// Page buttons:
controller.articlePage.trigger((category: 'tech', page: 3));
```

### Load More (Infinite Scroll)

`loadMore` wraps an existing page query and collects its pages into one `LoadMoreData`. The page query takes `({F filter, PP page})`, so every type argument is inferred:

```dart
class ArticleController extends TrooperController {
  late final _articlePage =
      query<Page<Article>, ({({String category}) filter, int page})>(
        namespace: 'article_feed_page',
        fetch: (p) => api.getArticles(category: p.filter.category, page: p.page),
        config: const TrooperConfig.noCache(),
      );

  late final articleFeed = loadMore(
    source: _articlePage,
    initialPageParam: 1,
    nextPageParam: (last, all) => last.hasMore ? all.length + 1 : null,
  );
}

controller.articleFeed.watch(initialParameter: (category: 'tech'), eager: true);

// When the list is scrolled near its end (e.g. from a ScrollController listener):
controller.articleFeed.fetchNextPage();
```

- `get(filter)` / `refresh(filter)` (re)load the first page. A new filter resets the feed.
- `fetchNextPage()` appends the next page. Concurrent calls share one request, and it does nothing at the end of the list or after a failed page.
- The feed stays `DataLoaded` while a next page loads or fails. Render the footer from `data.isFetchingNextPage`, `data.nextPageError`, and `data.hasNextPage`, and call `retryNextPage()` from a retry button.
- `LoadMoreData<List<E>, PP>.items` flattens all pages into one list.
- Invalidating the page query (for example via a mutation's `invalidateOnSuccess`) reloads the feed's first page.
- Give the page query `persist:` and a `timeToLive` instead of `noCache()`, and the feed starts with the stored first page, also without a network. A fresh page is shown without a request. An expired page is shown as `DataRefreshing` while it loads again, and as `DataError.staleData` if that fails, unless `stalePolicy` is `discardStaleOnRefresh`. Further pages always come from the source.
- Watch the feed, not the page query. The page query only holds the most recently requested page.

---

## LocalTrooper & KeyedLocalTrooper

Used for local state that changes immediately upon user interaction:

```dart
final counter = LocalTrooper<int>(
  namespace: 'counter',
  initialValue: 0,
);

counter.update((current) => current + 1);
counter.set(10);
counter.reset();
```

### Persistent Storage Support
Every trooper takes an optional `persist:` argument, created from a `StorageBackend`. It works the same for `query`, `keyedQuery`, `local`, `keyedLocal`, `stream` and `keyedStream`:
```dart
// A model implements Persistable<Itself> and has a fromJson constructor.
class User implements Persistable<User> {
  const User(this.name);
  factory User.fromJson(Map<String, dynamic> json) => User(json['name'] as String);
  final String name;
  @override
  Map<String, dynamic> toJson() => {'name': name};
}

class SettingsController extends TrooperController {
  SettingsController(this._api, this._storage);
  final Api _api;
  final StorageBackend _storage;

  late final profile = query<User, ()>(
    namespace: 'profile',
    fetch: (_) => _api.getProfile(),
    persist: _storage.json(User.fromJson),
  );
  late final theme = local<AppTheme>(
    namespace: 'theme',
    initialValue: .light,
    persist: _storage.enumeration(AppTheme.values),
  );
}
```

- Lists: `storage.jsonList(User.fromJson)`; maps by string key: `storage.jsonMap(User.fromJson)`; primitives: `storage.string`, `.integer`, `.doublePrecision`, `.boolean`, `.dateTime`; generic or foreign types: `storage.jsonWith(fromJson: ..., toJson: ...)`; anything else: `.to(storage, codec)` with a `TrooperCodec`.
- A sealed class implements `Persistable` on its base type, not on its cases. Pass the `fromJson` of the base type.
- The type must match exactly. `'User Function(...)' can't be assigned to 'Persistable<User> Function(...)'` means that the class lacks `implements Persistable<User>` (with the type argument).
- `fromJson` must restore everything `toJson` writes. Debug builds throw a `TrooperCodecException` otherwise.
- Parameters and entity keys of persisted troopers: simple values or records of them. A class needs a `toString()` with all fields (`stringify => true` with Equatable).
- Change the `namespace` when the data type of a persisted trooper changes.
- Leave `persist:` out unless the data must survive an app restart. There is no controller-wide or global storage.
- Persisted local state never expires. Fetched data follows `timeToLive`. With `TrooperConfig.noCache()`, queries and streams store nothing.

L2 data is stored as **plain text** (JSON envelope; keys contain `namespace` and the parameter's `toString()`). Never persist tokens or personal data unencrypted: leave `persist:` out for such queries, or wrap the backend in an encrypting `StorageBackend` decorator (values only, keys stay plain for prefix purges).

**Logout**: `await storage.clear()`. It empties the troopers on this storage at once and deletes their entries, also those of troopers not used since the start.
- Data that must stay gets a scope: `persist: storage.scope('device').enumeration(ThemeMode.values)`. Every scope is a storage with its own `clear()`. Without a scope, data is deleted.
- Troopers without `persist:` follow only if their controller has `super(clearWith: storage)`. Set it on every controller that outlives a logout.
- Do not use `controller.clear()` for a logout with persisted data: it misses `late final` troopers that were not used yet, and it deletes scoped data too.
- Sign out before clearing, and share one storage object.
- Write an adapter as `final class MyStorage extends StorageBackend` with `read`, `write`, `delete` and `getAllKeys`. `clear()` and `scope()` are inherited; never override them (the analyzer warns).

---

## StreamTrooper & KeyedStreamTrooper

Connects external push streams (WebSockets, SSE, Firebase listeners) to the Trooper reactive pipeline:

```dart
final liveTicker = StreamTrooper<double, ({String symbol})>(
  namespace: 'ticker',
  streamFactory: (param, token) => webSocketClient.subscribe(param.symbol),
  onConnect: (param, token) async => print('Subscribing to ${param.symbol}'),
  onDisconnect: () => print('Unsubscribed from ticker'),
  onRefresh: (param) => webSocketClient.requestSnapshot(param.symbol),
  keepAlive: false, // Disconnects when last watcher unsubscribes
);
```

---

## TrooperMutation

Use `TrooperMutation` for actions that mutate server-side state (POST, PUT, DELETE).

### Key Features:
- **FIFO Execution**: Rapid clicks are queued and processed sequentially without race conditions.
- **Automatic Invalidation**: Automatically invalidates queries when the mutation succeeds.

```dart
final updateProfile = TrooperMutation<User, ({String name, String email})>(
  namespace: 'update_profile',
  action: (param) => api.updateProfile(name: param.name, email: param.email),
  invalidateOnSuccess: [profile],
);

// Execute directly:
final updatedUser = await updateProfile((name: 'Alice', email: 'alice@example.com'));
```

---

## TrooperController & Architecture

Group related troopers into a feature controller. The controller automatically provides:
- Shared memory cache across all child troopers.
- Shared query and mutation queues.
- Automatic cascade of `initialize()`, `pause()`, `resume()`, `recover()`, and `dispose()`.
- Shared defaults via `TrooperController(defaultConfig: ...)`. An app-wide default is set once with `TrooperConfig.setDefault(config)` in `main()` before the first trooper (later calls throw a `StateError`; tests call `TrooperConfig.resetDefault()`). Precedence: trooper `config` > controller `defaultConfig` > global default > `const TrooperConfig()`.

Extend `TrooperController`; never `implements` it. The lifecycle drivers are `@nonVirtual`: override the hooks `onInit`, `onPause`, `onResume`, `onRecover`, `onDependenciesChanged` and `onDispose` instead. Factories come in pairs where the callback differs: `query`/`cancellableQuery`, `keyedQuery`/`cancellableKeyedQuery`, `keyedLocal`/`keyedLocalBuilder`, `mutation`/`cancellableMutation`.

```dart
class UserFeatureController extends TrooperController {
  UserFeatureController({required ApiClient api}) {
    userProfile = keyedQuery<int, UserProfile, ()>(
      namespace: 'user_profile',
      fetch: (id, _) => api.getUser(id),
      config: const TrooperConfig(timeToLive: Duration(minutes: 10)),
    );

    editBio = mutation<void, ({int id, String bio})>(
      namespace: 'edit_bio',
      action: (param) => api.updateBio(param.id, param.bio),
      sideEffects: TrooperMutationSideEffects(
        onSuccess: (_, param) => userProfile.invalidateKey(param.id),
      ),
    );
  }

  late final KeyedQueryTrooper<int, UserProfile, ()> userProfile;
  late final TrooperMutation<void, ({int id, String bio})> editBio;
}
```

---

## Critical Rules & Gotchas

1. **Parameterless `current()` & `currentData()`**:
   - `query.current()` and `query.currentData()` never take arguments.
   - Keyed troopers use `query.currentKey(key)` and `query.currentKeyData(key)` to inspect an individual key.
2. **`eager` Defaults to `false`**:
   - `trooper.watch()` does not trigger a network call. Pass both `initialParameter` and `eager: true` (for `P == ()`: `watch(initialParameter: (), eager: true)`); without `initialParameter`, `eager` has no effect.
3. **Invalidate or clear**:
   - `invalidate()` means "the server has newer data": it drops cache and storage of the namespace for all parameters and loads again if someone watches. The old data stays visible as `DataRefreshing`. `keyed.invalidateKey(key)` does this for one key.
   - Data on an open screen does not reload when its `timeToLive` ends. Set `TrooperConfig(refetchBeforeExpiry: Duration(seconds: 20))` for that, and use the side effect `onExpired` for other reactions.
   - `clear()` means "delete", on controllers, storages and every trooper: nothing is loaded again. For a logout, see Persistent Storage Support. Own classes in `extraInvalidatables` implement `Clearable`. Do not use `invalidateOnSuccess: [this]` for a logout.
   - `controller.invalidate()` and `didChangeDependencies()` leave local troopers alone, and so does `invalidate()` on a local trooper itself. `clear()` returns it to its initial value.
4. **Named Parameters for Optionals**:
   - Always use named parameters for optional arguments (e.g. `cancel({String? reason})`, `watch({P? initialParameter, bool eager = false})`).
5. **Class Naming Consistency**:
   - Always use `QueryTrooper` (not `TrooperQuery`).
   - Always use `KeyedQueryTrooper` (not `KeyedTrooperQuery`).
6. **Keyed access**:
   - Read a single key through the subscript operator: `keyed[id].get(())` returns via an `Accessor<T, P>`. There is no `key(id)` alias.
   - `accessor.withParams(parameter)` binds the parameter and returns an `Accessor<T, ()>` for widgets and blocs. A query without a key still has one state: make the value a key to show several at once.
7. **After `dispose()`**:
   - Loading, writing, emitting, connecting, executing and watching throw a `StateError`; `current()`/`currentData()` return the last state; `invalidate()` and lifecycle calls are no-ops.
8. **Open-ended catalogues**:
   - `TrooperEvent` and `TrooperException` can gain subtypes in minor releases: give every `switch` over them a default case. Codec failures are `TrooperCodecException`, backend failures `TrooperStorageException`.
9. **Testing**:
   - Concrete troopers are `final` and cannot be mocked with `implements`. Depend on `Accessor`/`KeyedAccessor` and use `FakeAccessor` or `FakeKeyedAccessor` (`package:trooper/testing.dart`), or use a real controller with a fake API.
10. **`StorageBackend`** has exactly `read`, `write`, `delete` (returns the removed value or `null`) and `getAllKeys`. Methods may throw; Trooper reports and continues without L2.

---

## Step-by-Step Feature Workflow

When adding a new data feature:

- [ ] **Step 1: Define Models**. Create immutable data classes for the domain entity.
- [ ] **Step 2: Choose Trooper Type**.
  - Read-only HTTP/REST -> `QueryTrooper` (or `KeyedQueryTrooper` if partitioned by key).
  - Mutable local state -> `LocalTrooper` (or `KeyedLocalTrooper`).
  - Push stream / WebSocket -> `StreamTrooper` (or `KeyedStreamTrooper`).
  - Command / Action -> `TrooperMutation`.
- [ ] **Step 3: Configure Caching & SWR**.
  - Set `timeToLive` based on data volatility (e.g. 5 minutes).
  - Set `stalePolicy: StalePolicy.keepStaleWhileRevalidate` for smooth UX.
- [ ] **Step 4: Compose in a Controller**. Subclass `TrooperController` and register the troopers using factory methods (`query`, `keyedQuery`, `mutation`, `local`).
- [ ] **Step 5: Write Unit Tests**. Use `test()` or `fake_async` to verify initial fetch, SWR background update, and mutation invalidation.

---

## Production-Grade Code Examples

### 1. Complete Repository Module with Caching, SWR, and Mutation

```dart
import 'package:trooper/trooper.dart';

class ArticleRepository extends TrooperController {
  ArticleRepository({required ApiClient api}) {
    // Keyed query for individual articles
    articleDetails = keyedQuery<int, Article, ()>(
      namespace: 'article_details',
      fetch: (id, _) => api.getArticle(id),
      config: const TrooperConfig(
        timeToLive: Duration(minutes: 10),
        stalePolicy: StalePolicy.keepStaleWhileRevalidate,
      ),
    );

    // Classic paged list query: every page is fetched fresh (see Pagination)
    articleList = query<List<Article>, ({String category, int page})>(
      namespace: 'article_list',
      fetch: (p) => api.getArticles(category: p.category, page: p.page),
      config: const TrooperConfig.noCache(),
    );

    // Mutation that invalidates both the list and the affected article
    publishArticle = mutation<Article, ({String title, String category})>(
      namespace: 'publish_article',
      action: (p) => api.postArticle(title: p.title, category: p.category),
      invalidateOnSuccess: [articleList, articleDetails],
    );
  }

  late final KeyedQueryTrooper<int, Article, ()> articleDetails;
  late final QueryTrooper<List<Article>, ({String category, int page})> articleList;
  late final TrooperMutation<Article, ({String title, String category})> publishArticle;
}
```
