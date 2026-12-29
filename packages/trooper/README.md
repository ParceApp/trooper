# Trooper

[![Dart SDK](https://img.shields.io/badge/Dart-3.12%2B-blue.svg)](https://dart.dev)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)

Trooper is an architectural blueprint and reactive data-flow framework for Dart, designed specifically for medium to large-scale applications.

It gives your team a clear, predictable guide for handling asynchronous data fetching, multi-tier caching, real-time push streams, retry policies, timeouts, and background revalidation. Because the core has zero Flutter dependencies, you can use the exact same data patterns across Flutter apps, backend services (Dart Frog, Serverpod), or CLI workers.

If you know TanStack Query from the web, Trooper follows a similar mental model: server data should be cached, deduplicated, and kept fresh automatically, so you can stop manually coordinating loading spinners and cache maps.

## Table of Contents

- [Why Trooper?](#why-trooper)
- [Architecture at a Glance](#architecture-at-a-glance)
- [Quickstart](#quickstart)
- [The 7 Core Building Blocks](#the-7-core-building-blocks)
- [Batch Operations for Keyed Troopers](#batch-operations-for-keyed-troopers)
- [Pagination](#pagination)
- [Parameterless Troopers](#parameterless-troopers)
- [The State Model: StatefulData](#the-state-model-statefuldata)
- [Concurrency & Request Deduplication](#concurrency--request-deduplication)
- [Retry Policies & Timeouts](#retry-policies--timeouts)
- [Cache Configuration](#cache-configuration-trooperconfig)
- [Persistence & Sensitive Data](#persistence--sensitive-data)
- [Observability & Logging](#observability--logging)
- [Errors](#errors)
- [Lifecycle & Disposal](#lifecycle--disposal)
- [Testing](#testing)
- [API Stability](#api-stability)
- [Ecosystem](#ecosystem)
- [License](#license)

## Why Trooper?

In growing codebases, data handling often fragments when every feature invents its own way of caching, reloading, and tracking state. Trooper introduces a clean, unified architectural standard:

- **Automatic Request Deduplication**: When multiple components request the same resource concurrently, Trooper executes only one fetch and shares the in-flight Future with all callers.
- **Zero-Flicker SWR (Stale-While-Revalidate)**: `DataRefreshing<T>` extends `DataLoaded<T>`. When data refreshes in the background, your UI keeps showing the existing content. No layout jumps, no unnecessary loading spinners.
- **Declarative Retries & Timeouts**: Configure automatic exponential backoff with `RetryPolicy` and granular request timeouts with `TrooperConfig(timeout: ...)`.
- **Composition Over Inheritance**: Instead of writing dozens of boilerplate classes for every endpoint, you assemble queries, mutations, streams, and local state directly inside a feature controller (`TrooperController`).
- **Type-Safe Records**: Parameters use native Dart 3 records like `({String query, int page})`. Everything is strictly typed without generating extra model classes.
- **Reliable Lifecycles**: Controllers take care of their children. When a controller is disposed, all active stream subscriptions, cache watchers, and cancellation tokens are cleaned up automatically.


### Trooper separates concerns into three clear layers:

```text
┌─────────────────────────────────────────────────────────────┐
│                       INBOUND PORTS                         │
│       Flutter Widgets   │   BLoC / Cubits   │   CLI / Tests │
└──────────────────────────────┬──────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────┐
│                    APPLICATION LAYER                        │
│                     TrooperController                       │
│    (Feature scoping, shared caches, lifecycle management)   │
└──────────────────────────────┬──────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────┐
│                       TROOPER ENGINE                        │
│   • QueryTrooper (SWR Caching)   • KeyedQueryTrooper        │
│   • LocalTrooper (Memory State)  • KeyedLocalTrooper        │
│   • StreamTrooper (Push/Sockets) • KeyedStreamTrooper       │
│   • TrooperMutation (Commands)   • TrooperQueryQueue        │
│   • StatefulData (State Model)   • CacheStore (L1 / L2)     │
└─────────────────────────────────────────────────────────────┘
```

## Quickstart

New here? Start with [Getting started](https://github.com/ParceApp/trooper/blob/main/docs/guide/getting-started.md), which
explains each idea on the way. There are also guides for
[team architecture](https://github.com/ParceApp/trooper/blob/main/docs/guide/team-architecture.md) and
[performance and freshness](https://github.com/ParceApp/trooper/blob/main/docs/guide/performance-and-freshness.md).

Add `trooper` to your `pubspec.yaml`. It is not on pub.dev yet, so use a git dependency:

```yaml
dependencies:
  trooper:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper
```

### 1. Key or Parameter?

- A **key** says *which* object you want: user 1, user 2, the chat room `dart`. Every key has
  its own state, its own cache entries and its own `[]`: `controller.user[1]`.
- A **parameter** says *how* you ask the API for it: search term, language, sorting, page. All
  parameters share one state, and the new value replaces the old one.

Ask yourself: can two of these values be on screen at the same time? If yes, use a key
(`keyedQuery`). If the new value replaces the old one, use a parameter (`query`). IDs are
practically always keys.

### 2. Define a Feature Controller

Create a controller that groups your queries, local state, and mutations:

```dart
import 'package:trooper/trooper.dart';

class UserController extends TrooperController {
  UserController(this._api);

  final ApiService _api;

  // One user per ID, with 5-minute TTL, SWR, and exponential retry
  late final user = keyedQuery<int, User, ()>(
    namespace: 'user',
    fetch: (id, _) => _api.getUser(id),
    config: const TrooperConfig(
      timeToLive: Duration(minutes: 5),
      retryPolicy: RetryPolicy.exponential(maxRetries: 3),
      timeout: Duration(seconds: 10),
    ),
  );

  // One search field: a new term replaces the old result
  late final search = query<List<User>, ({String term})>(
    namespace: 'user_search',
    fetch: (param) => _api.searchUsers(param.term),
  );

  // In-memory reactive state (e.g. active UI tab)
  late final activeTab = local<String>(
    namespace: 'active_tab',
    initialValue: 'overview',
  );

  // Mutation that reloads the changed user and the search result
  late final updateBio = mutation<User, ({int id, String newBio})>(
    namespace: 'update_bio',
    action: (param) => _api.updateBio(param.id, param.newBio),
    invalidateOnSuccess: [search],
    sideEffects: TrooperMutationSideEffects(
      onSuccess: (_, param) => user.invalidateKey(param.id),
    ),
  );
}
```

### 3. Use the Controller

```dart
void main() async {
  final controller = UserController(api);
  await controller.initialize();

  // 1. First get fetches user 42 from network and caches the result in L1 memory
  final user = await controller.user[42].get(());
  print('Loaded: ${user.name}');

  // 2. Second get returns instantly from L1 memory cache (0ms)
  final cached = await controller.user[42].get(());

  // 3. Search with a parameter
  final found = await controller.search.get((term: 'dart'));

  // 4. Set local state
  controller.activeTab.set('settings');

  // 5. Change data via mutation
  await controller.updateBio((id: 42, newBio: 'Dart enthusiast'));
  // User 42 and the search result are out of date now and load again when needed.

  // 6. Clean up all resources when finished
  await controller.dispose();
}
```

## The 7 Core Building Blocks

Trooper provides seven specialized building blocks depending on what kind of data you handle:

| Building Block | Controller Method | What it is for |
| :--- | :--- | :--- |
| **`QueryTrooper<T, P>`** | `query(...)`, `cancellableQuery(...)` | Asynchronous reads with caching, SWR background refresh, and request deduplication. |
| **`KeyedQueryTrooper<K, T, P>`** | `keyedQuery(...)`, `cancellableKeyedQuery(...)` | Queries partitioned dynamically by entity key `K` (e.g. ID, slug, category). |
| **`LocalTrooper<T>`** | `local(...)` | In-memory reactive state with optional persistent storage backing. |
| **`KeyedLocalTrooper<K, T>`** | `keyedLocal(...)`, `keyedLocalBuilder(...)` | In-memory state partitioned by key (e.g. drafts or dynamic filters per item). |
| **`StreamTrooper<T, P>`** | `stream(...)` | Connects push-based streams (WebSockets, SSE, event buses) into `StatefulData`. |
| **`KeyedStreamTrooper<K, T, P>`** | `keyedStream(...)` | Multi-channel push streams partitioned by key (e.g. chat rooms, live sensors). |
| **`TrooperMutation<T, P>`** | `mutation(...)`, `cancellableMutation(...)` | Command operations with sequential execution queuing and declarative cache invalidation. |

The `cancellable…` variants pass a `TrooperCancelToken` to the fetch or action, which is
cancelled when the request is superseded, invalidated or disposed.
`keyedLocalBuilder` takes an `initialValueFactory` per key instead of one `initialValue`.

Keyed troopers are read per key through the subscript operator, which returns an
`Accessor`: `controller.orders[42].get(())`. The `…Key` methods (`getKey`, `setKey`,
`watchKey` …) are the trooper-side primitives behind it.

## Parameterless Troopers

The types always come in the order key, data, parameter: `query<T, P>`, `keyedQuery<K, T, P>`,
`mutation<T, P>`. `T` is what you get back, `P` is the record you pass in. Local state never
has a parameter: `local<T>`, `keyedLocal<K, T>`, `set(value)`.

When a trooper needs no parameter, declare `P` as `()` and pass the empty record
explicitly. There is no shorthand: a forgotten parameter stays a compile-time error.

```dart
class ProfileController extends TrooperController {
  late final profile = query<User, ()>(
    namespace: 'profile',
    fetch: (_) => api.getProfile(),
  );

  late final logout = mutation<void, ()>(
    namespace: 'logout',
    action: (_) => api.logout(),
    // invalidateOnSuccess would load the profile again.
    sideEffects: TrooperMutationSideEffects(onSuccess: (_, _) => clear()),
  );
}

await controller.profile.get(());
controller.profile.watch(initialParameter: (), eager: true);
await controller.logout(());
```

`invalidateOnSuccess` always invalidates every key of a keyed trooper. To reload only the key
that a mutation changed, use `onSuccess`, which also receives the parameter:

```dart
late final addComment = mutation<Comment, ({int postId, String text})>(
  namespace: 'add_comment',
  action: (p) => api.addComment(p.postId, p.text),
  sideEffects: TrooperMutationSideEffects(
    onSuccess: (_, p) => comments.invalidateKey(p.postId),
  ),
);
```


## The State Model: StatefulData

Every query, local state, and stream emits `StatefulData<T>`, a sealed hierarchy designed for Dart 3 pattern matching:

```dart
switch (state) {
  case DataInitial():
    // Operation has not started yet
    showEmptyPlaceholder();

  case DataLoading():
    // Initial fetch in flight (no data available yet)
    showLoadingSpinner();

  case DataRefreshing(:final data):
    // SWR background refresh in flight:
    // Keep showing data, but display a subtle spinner or progress bar
    renderContent(data, isRefreshing: true);

  case DataLoaded(:final data):
    // Data is fresh and ready
    renderContent(data, isRefreshing: false);

  case DataError(:final error, :final staleData):
    // Operation failed. If staleData is present, you can show an error banner
    // while still letting the user see previously cached data!
    showError(error, fallbackData: staleData);
}
```

### Why `DataRefreshing extends DataLoaded` Matters

In standard state architectures, refreshing data often forces a jump back to a generic `Loading` state. The UI unmounts its content and shows a full-page spinner.

In Trooper, `DataRefreshing<T>` inherits from `DataLoaded<T>`. If your UI checks `state.isLoaded` or patterns on `case DataLoaded(:final data)`, it continues matching during background revalidation. Zero flicker, zero layout shifts.

## Concurrency & Request Deduplication

Trooper handles common concurrency hazards out of the box:

### Request Deduplication
If 10 components call `user[42].get(())` at the exact same moment, `TrooperQueryQueue` coalesces them into a single in-flight `Future`. All 10 callers receive the same result without hammering your backend.

### Cooperative Cancellation
Queries and mutations support `TrooperCancelToken`. Trooper cancels the token when a request is superseded, invalidated or disposed:

```dart
late final search = cancellableQuery<List<Item>, ({String text})>(
  namespace: 'search',
  // Pass the token on to your HTTP client, or check it between steps.
  fetch: (param, token) => api.search(param.text, token),
);
```

### Sequential Mutation Queuing
When users click an "Add to Cart" or "Save" button rapidly, mutations are placed in a FIFO `TrooperMutationQueue`. Each mutation awaits the completion of the previous one, preventing race conditions on shared backend state.

## Batch Operations for Keyed Troopers

All keyed troopers (`KeyedQueryTrooper`, `KeyedLocalTrooper`, `KeyedStreamTrooper`, and `KeyedAccessor`) support first-class batch operations:

```dart
// Read multiple items concurrently
final batch = await controller.orders.getAll([101, 102, 103], const ());

// Refresh multiple items concurrently bypassing cache
final refreshed = await controller.orders.refreshKeys([101, 102], const ());

// Invalidate multiple items at once
controller.orders.invalidateKeys([101, 102]);

// Batch mutate and persist local state
await drafts.setAllAsync({'doc1': 'Draft 1', 'doc2': 'Draft 2'});
```

## Invalidate or Clear

`invalidate()` always means "out of date, load again". `clear()` always means "delete". Both
exist on controllers, queries, streams, feeds and local state.

| Call | Cache and storage | On screen | Loads again |
| :--- | :--- | :--- | :--- |
| `invalidate()`, `invalidateKey(key)`, `invalidateOnSuccess` | deleted | old data as `DataRefreshing` | if someone watches |
| `clear()`, `removeKey(key)` | deleted | empty (`DataInitial`), local state its initial value | no |

- Use `invalidate()` when the server has newer data. Several calls in the same moment load
  once. If loading fails, the old data stays available as `DataError.staleData`,
  unless `stalePolicy` is `StalePolicy.discardStaleOnRefresh`.
- On logout, call `clear()` on the storage instead of single controllers, see
  [Logout](#logout). Without persisted data, `controller.clear()` is enough.
- `invalidate()` does nothing on local troopers, because what the user entered cannot be loaded
  again. `clear()` deletes the value and its stored copy and shows the initial value.
- `clear()` on a mutation also hides the outcome of a run that has not finished, so data of the
  previous user does not appear after a logout. The run itself is not cancelled.
- Your own classes in `extraInvalidatables` implement `Clearable` next to `Invalidatable` if
  `controller.clear()` should delete their data. Without it, they are only invalidated.

## Freshness After a Break

`controller.resume()` (the app is back in the foreground) loads watched queries whose data
has expired. `controller.recover()` (the network is back) does the same and also retries
failed queries. The old data stays visible meanwhile. Values written with `set()` are kept.
Turn it off with `TrooperConfig(refetchOnResume: false, refetchOnReconnect: false)`.

## Freshness on an Open Screen

Data does not reload just because its time to live ends while someone looks at it. Set
`refetchBeforeExpiry` if it should:

```dart
late final offer = query<Offer, ({int id})>(
  namespace: 'offer',
  fetch: (p) => api.getOffer(p.id),
  config: const TrooperConfig(
    timeToLive: Duration(minutes: 5),
    // Starts the request 20 seconds before the end. Duration.zero: at the end.
    refetchBeforeExpiry: Duration(seconds: 20),
  ),
  sideEffects: TrooperSideEffects(
    // For anything else that should happen when visible data expires.
    onExpired: (offer, p) => showHint('Offer ${p.id} has expired'),
  ),
);
```

- The data stays visible while it loads. If the response takes longer than 20 seconds, the data
  expires: `onExpired` runs, and `stalePolicy` decides whether the data stays until the response arrives.
- Only watched queries and keys load, and nothing loads after `pause()`. Each of them sends one
  request per `timeToLive`, so it is off by default.
- After a failure nothing loads until `recover()` or the next `get()`. Use a `retryPolicy` for retries.
- Values written with `set()` are kept. Streams and local state ignore `refetchBeforeExpiry`.
  `onExpired` also runs for streams.
- A `loadMore` feed is not covered: loading its first page again would drop the other pages.

## Binding a Parameter

Widgets and blocs should not need to know the parameter of a query. `withParams()` binds it:

```dart
final Accessor<List<Book>, ()> dogs = controller.search.withParams((query: 'dogs'));

dogs.watch(initialParameter: (), eager: true);
await dogs.get(());
```

This chooses how the API is asked, it does not create a second state. When another screen
loads `search.withParams((query: 'cats'))`, the first screen shows cats as well. That is right
for one search field. If several searches are visible at the same time, make the term a key:
`search['dogs']` and `search['cats']`.

Key and parameter also work together. `book[1].withParams((language: 'de'))` replaces the
state of book 1 only.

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
- `LoadMoreData<List<E>, PP>.items` flattens all pages into one list. It only exists if a page is itself a `List`; otherwise read `data.pages`.
- Invalidating the page query (for example via a mutation's `invalidateOnSuccess`) reloads the feed's first page.
- If the first page does not fill the screen, nobody can scroll. Call `fetchNextPage()` once after the first page as well, for example when `maxScrollExtent` is `0`.
- Give the page query `persist:` and a `timeToLive` instead of `noCache()`, and the feed starts with the stored first page, also without a network. A fresh page is shown without a request. An expired page is shown as `DataRefreshing` while it loads again, and as `DataError.staleData` if that fails, unless `stalePolicy` is `discardStaleOnRefresh`. Further pages always come from the source.
- Watch the feed, not the page query. The page query only holds the most recently requested page.

## Retry Policies & Timeouts

Configure declarative retry strategies with linear or exponential backoff:

```dart
// Exponential backoff: 3 retries, initial delay 250ms, multiplier 2.0, with jitter
final retryPolicy = RetryPolicy.exponential(
  maxRetries: 3,
  initialDelay: const Duration(milliseconds: 250),
  backoffMultiplier: 2.0,
  maxDelay: const Duration(seconds: 5),
  retryWhen: (error) => error is SocketException,
  // Each delay is randomized down to 50% (default) so clients that failed
  // together do not retry in lockstep. Use jitter: 0 for exact delays.
  jitter: 0.5,
);

// Apply via TrooperConfig
final config = TrooperConfig(
  timeout: const Duration(seconds: 8),
  retryPolicy: retryPolicy,
);
```

## Cache Configuration (`TrooperConfig`)

Control caching behavior declaratively:

```dart
// Standard 1-minute cache with SWR
const config = TrooperConfig();

// Custom TTL with keep-stale-while-revalidate policy
const customConfig = TrooperConfig(
  timeToLive: Duration(minutes: 10),
  stalePolicy: StalePolicy.keepStaleWhileRevalidate,
);

// Ephemeral (TTL = 0, always fetches fresh data). Visible data stays on screen
// while it loads again and if that fails.
const noCache = TrooperConfig.noCache();
```

### Memory bounds

By default nothing is bounded: the L1 `CacheStore` keeps entries until they expire and are
accessed (or `evictionInterval` prunes them), and keyed troopers keep the state of every key
they have seen. For a growing key space (chat rooms, detail pages by ID), bound both:

```dart
class ChatController extends TrooperController {
  ChatController() : super(defaultCache: CacheStore(maxEntries: 500)); // LRU

  late final rooms = keyedQuery<String, Room, ()>(
    namespace: 'room',
    fetch: (id, _) => api.room(id),
    // Drop a room's in-memory state once nobody watches it; the cached
    // data comes back instantly on the next watch/get.
    releaseUnwatchedKeys: true,
  );
}
```

## Persistence & Sensitive Data

Data lives in memory by default. With `persist:`, a trooper also stores it on the device
(L2), so that it is there right after an app restart, even without a connection. Most
troopers do not need it. It takes two steps:

**1. The model says that it can be persisted.** It implements `Persistable` and has a
`fromJson` constructor. With `json_serializable` or `freezed`, only
`implements Persistable<User>` is new; both generate the rest.

<!-- snippet: packages/trooper/example/persistence/main.dart#model -->
```dart
class User implements Persistable<User> {
  const User({required this.id, required this.name});

  factory User.fromJson(Map<String, dynamic> json) =>
      User(id: json['id'] as int, name: json['name'] as String);

  final int id;
  final String name;

  @override
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}
```

**2. The trooper says where.** Pass the storage to the controller and use it in `persist:`.

<!-- snippet: packages/trooper/example/persistence/main.dart#controller -->
```dart
class SettingsController extends TrooperController {
  SettingsController(this._api, this._storage);

  final Api _api;
  final StorageBackend _storage;

  // Shown at once after a restart, even without a connection.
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

  // Most troopers need no storage: leave persist out.
  late final selectedTab = local<int>(
    namespace: 'selected_tab',
    initialValue: 0,
  );
}
```

If something is missing, the editor and the compiler report it. These messages are common:

| Message | What to do |
| :--- | :--- |
| `Missing concrete implementation of 'PersistableModel.toJson'` | Add `toJson()` to the class. |
| `'User Function(…)' can't be assigned to the parameter type 'Persistable<User> Function(…)'` | Write `implements Persistable<User>` on the class. `<User>` must be there. |
| `'User Function(…)' can't be assigned to the parameter type 'Persistable<List<User>> Function(…)'` | The trooper holds a list. Use `jsonList` instead of `json`. |
| `'StoredAs<String>' can't be assigned to the parameter type 'Persistence<User>'` | This stores a `String`, but the trooper holds a `User`. Pick the matching line of the next table. |

The compiler cannot see whether `fromJson` reads everything that `toJson` writes. Debug builds
try it with every value they store, and throw a `TrooperCodecException` that names the field.

| Data | `persist:` |
| :--- | :--- |
| `User` | `storage.json(User.fromJson)` |
| `List<User>` | `storage.jsonList(User.fromJson)` |
| `Map<String, User>` | `storage.jsonMap(User.fromJson)` |
| An enum | `storage.enumeration(AppTheme.values)` |
| `String`, `int`, `double`, `bool`, `DateTime` | `storage.string`, `.integer`, `.doublePrecision`, `.boolean`, `.dateTime` |
| A generic type or one from another package | `storage.jsonWith(fromJson: …, toJson: …)` |
| Anything else, for example `List<int>` | `.to(storage, .list(.integer))` with a `TrooperCodec` |

Each of them also stores `null` if the type of the trooper is nullable. A sealed class
implements `Persistable` on its base type, so that every case can be stored. Queries and
streams with `TrooperConfig.noCache()` store nothing.

What happens after a restart:

- **Queries** show the stored value first. If it is older than `timeToLive`, they load a new
  one in the background. **Streams** show it until the first event arrives.
- **Local state** never expires, because it cannot be loaded again. `controller.initialize()`
  restores it. A key of a `keyedLocal` is restored by `getKey` or `watchKey(key, eager: true)`.
- An entry that cannot be read, for example after a change of the model, is reported as a
  `PersistenceErrorEvent`. Queries load it again. Local state starts with its initial value.
- If a trooper gets another data type, also change its `namespace`. An `int` stored as `5` would
  otherwise come back as the `String` `'5'`.

Parameters and entity keys are part of the storage key. Use simple values or records of them,
such as `(category: 'shoes', page: 1)`. A class needs a `toString()` that contains all its
fields. With `package:equatable`, override `stringify` to return `true`, because release builds
otherwise print only the class name. Trooper does not store data for a parameter it cannot tell
apart, and debug builds report that.

### Logout

One line deletes the data of the user:

```dart
await storage.clear();
```

It empties the troopers that use this storage at once, cancels their requests and loads
nothing again. Then it deletes what they stored, also in screens that nobody opened since the
app started. Two things are up to you: what should stay, and data that is only in memory.

<!-- snippet: packages/trooper/example/logout/main.dart#simple -->
```dart
class ShopController extends TrooperController {
  ShopController(this._api, this._storage) : super(clearWith: _storage);

  final Api _api;
  final StorageBackend _storage;

  // Deleted on logout.
  late final orders = query<List<Order>, ()>(
    namespace: 'orders',
    fetch: (_) => _api.getOrders(),
    persist: _storage.jsonList(Order.fromJson),
  );

  // Stays on the device.
  late final theme = local<AppTheme>(
    namespace: 'theme',
    initialValue: .light,
    persist: _storage.scope('device').enumeration(AppTheme.values),
  );

  // Only in memory. Emptied on logout because of clearWith.
  late final search = query<List<String>, ({String term})>(
    namespace: 'search',
    fetch: (param) => _api.findProducts(param.term),
  );
}
```

- **`storage.scope('device')`** is a part of the storage that `storage.clear()` leaves alone.
  Whatever has no scope is deleted, so forgetting a scope never leaks data to the next user.
- **`clearWith: storage`** also empties the troopers of this controller that have no
  `persist:`. They know no storage, so without it they keep showing the data of the previous
  user until they load again. You do not need it if you dispose the controller on logout.

If your app has several lifetimes, you can name each of them. Every scope is a storage of its
own, with the same `json`, `string` and `clear()`:

<!-- snippet: packages/trooper/example/logout/main.dart#scopes -->
```dart
class ScopedShopController extends TrooperController {
  ScopedShopController(this._api, {required this.session, required this.device})
    : super(clearWith: session);

  final Api _api;
  final StorageBackend session;
  final StorageBackend device;

  late final orders = query<List<Order>, ()>(
    namespace: 'orders',
    fetch: (_) => _api.getOrders(),
    persist: session.jsonList(Order.fromJson),
  );

  late final theme = local<AppTheme>(
    namespace: 'theme',
    initialValue: .light,
    persist: device.enumeration(AppTheme.values),
  );
}
```

```dart
final session = storage.scope('session');
final device = storage.scope('device');

await session.clear(); // Deletes the orders, keeps the theme.
```

`session.clear()` deletes nothing else. Call `storage.clear()` as well if some troopers have no
scope.

Good to know:

- Sign out first, then clear. A request that starts after `clear()` stores its data again.
- `clear()` throws a `TrooperStorageException` if something could not be deleted. Call it again
  in that case, because private data may still be there.
- A query that a widget still watches stays empty until the next `get` or `trigger`. Screens that
  are built after the next login load with `watch(initialParameter: ..., eager: true)`.
- `controller.clear()` deletes everything in one controller, whatever its scope.
- Create the storage object once. Two objects over the same store do not know each other's
  troopers. This also applies to an [encrypting wrapper](#sensitive-data): clear both.

### Choosing a storage

A `StorageBackend` is a small adapter for a key-value store. On Flutter, this one uses
[`shared_preferences`](https://pub.dev/packages/shared_preferences):

```dart
final class PreferencesStorage extends StorageBackend {
  final _preferences = SharedPreferencesAsync();

  @override
  Future<String?> read(String key) => _preferences.getString(key);

  @override
  Future<void> write(String key, String value) =>
      _preferences.setString(key, value);

  @override
  Future<String?> delete(String key) async {
    final stored = await read(key);
    await _preferences.remove(key);
    return stored;
  }

  @override
  Future<Set<String>> getAllKeys() => _preferences.getKeys();
}
```

Create it once and share it between controllers. Tests use `InMemoryStorageBackend`.

### Sensitive data

Trooper itself does **not** encrypt anything:

- The value is stored as **plain text**: the codec output (usually JSON) inside a JSON
  envelope with `version`, `payload`, `createdAt` and optional expiry fields. Envelope
  version 1 is stable; entries with a missing or unknown version are discarded and fetched
  again.
- Storage keys have the layout `trooper:1:<namespace>:<parameter>[:<key>]`, built from
  `toString()` of parameter and entity key. Keys stay readable, because `invalidate()` and
  `clear()` find the entries of a namespace by this prefix. In a scope, `trooper@<scope>/`
  comes first. Do not put secrets into the parameters or entity keys of persisted queries.
- Release builds with `--obfuscate` rename the fields of named records in every build, so
  after an app update the entry of `(page: 3)` is no longer found and the data is fetched
  again. Give persisted queries of such apps a positional parameter: `(3,)`.

For tokens, personal or health data, either leave out `persist:` or wrap your backend so
values are encrypted at rest. A `StorageBackend` is small, so a decorator is enough:

```dart
/// Encrypts values (not keys) before they reach [inner].
final class EncryptedStorageBackend extends StorageBackend {
  EncryptedStorageBackend(
    this.inner, {
    required this.encrypt,
    required this.decrypt,
  });

  final StorageBackend inner;

  /// E.g. AES-GCM with a key from the platform keystore (package:cryptography).
  final Future<String> Function(String plainText) encrypt;
  final Future<String> Function(String cipherText) decrypt;

  @override
  Future<String?> read(String key) async {
    final stored = await inner.read(key);
    return stored == null ? null : decrypt(stored);
  }

  @override
  Future<void> write(String key, String value) async =>
      inner.write(key, await encrypt(value));

  @override
  Future<String?> delete(String key) async {
    final stored = await inner.delete(key);
    return stored == null ? null : decrypt(stored);
  }

  @override
  Future<Set<String>> getAllKeys() => inner.getAllKeys();
}
```

If `decrypt` throws (wrong key after a reinstall, tampered data), the trooper reports a
`PersistenceErrorEvent`. A query deletes the entry and fetches again.

On Flutter, a backend over the platform keystore
([`flutter_secure_storage`](https://pub.dev/packages/flutter_secure_storage)) is a ready-made
alternative for small values:

```dart
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

final class SecureStorageBackend extends StorageBackend {
  SecureStorageBackend([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<String?> delete(String key) async {
    final stored = await _storage.read(key: key);
    await _storage.delete(key: key);
    return stored;
  }

  @override
  Future<Set<String>> getAllKeys() async =>
      (await _storage.readAll()).keys.toSet();
}
```

### The `StorageBackend` contract

Your class extends `StorageBackend` and writes four methods: `read`, `write`, `delete` (which
returns the removed value, or `null`) and `getAllKeys`. `scope()` and `clear()` come from
Trooper. If your class has a `clear()` of its own, the editor warns about it: rename it, because
it would replace the one that empties the troopers.

- Every method may throw. Trooper reports the failure as a `PersistenceErrorEvent` and
  continues without L2; a failing backend never fails a read.
- A read that takes longer than `TrooperConfig.timeout` (5 seconds without one) counts as a
  miss.
- Calls can overlap, but Trooper runs its writes and deletes of one key one after the other, so
  the last one wins. `invalidate()` and `clear()` wait for running writes, and later writes
  wait for them. A call that hangs holds up the others for 5 seconds at most.
- The backend may be shared with app data. Trooper only touches keys that start with
  `trooper:`, or `trooper@<scope>/` in a scope, and never clears the backend as a whole.

## Observability & Logging

Trooper includes a built-in event bus for logging and diagnostics:

```dart
// Register console logger
TelemetryHub.global.registerLogger(ConsoleTrooperLogger());

// Or listen directly to events
TelemetryHub.global.events.listen((event) {
  print('[Trooper Event] $event');
});
```

`ConsoleTrooperLogger` never prints response payloads. Query parameters and entity keys
often contain personal data, so it prints them as a short stable hash
(`QueryKey(users, parameter: #1f3a9c2e)`). Use `ConsoleTrooperLogger(logParameters: true)`
for plain text, e.g. only in debug builds. Events themselves (`event.toString()`, a custom
listener) still contain the parameters, so mask them in your own loggers too.

Events track cache hits, cache misses, request durations, SWR triggers, persistence errors, and network failures with microsecond precision.

The set of events is closed (you cannot add your own), but new event types can appear in
minor releases. A `switch` over `TrooperEvent` therefore needs a default case.

## Errors

Fetch and action errors reach the caller unchanged. Errors raised by Trooper itself are
`TrooperException`s:

| Type | When |
| :--- | :--- |
| `TrooperCancelledException` | A request was cancelled (token, newer request, `invalidate()`). |
| `TrooperTimeoutException` | A request exceeded `TrooperConfig.timeout`. |
| `TrooperStorageException` | The storage backend failed, or Trooper discarded an unreadable entry. |
| `TrooperCodecException` | A value could not be converted to or from its persisted form. |

Persistence failures never fail a read; they are reported as `PersistenceErrorEvent` with
one of the last two types. Like the events, the set of exception types can grow in minor
releases, so `switch` statements need a default case.

## Lifecycle & Disposal

Disposing a controller disposes every trooper it created. After `dispose()`, every Trooper
type behaves the same:

- Calls that load, write, emit, connect, execute or start watching throw a `StateError`
  (methods returning a `Future` complete with it).
- `current()`, `currentData()` and other snapshots return the last state.
- `invalidate()`, `pause()`, `resume()`, `recover()` and `didChangeDependencies()` do
  nothing, so a mutation's `invalidateOnSuccess` never fails because a target is gone.
- `dispose()` can be called more than once.

`defaultCache`, `defaultQueryQueue` and `defaultMutationQueue` are not disposed with the
controller, because other controllers may share them. Whoever created them disposes them.

A child controller is managed with `late final settings = manage(SettingsController())`. If it
is first used after `initialize()`, it is initialized at that moment.

To hook into the lifecycle of a controller, override `onInit`, `onPause`, `onResume`,
`onRecover`, `onDependenciesChanged` or `onDispose`. The drivers (`initialize()`,
`dispose()` …) cannot be overridden; they call your hook and then the children.

### Default configuration

A trooper uses the first configuration that is set, in this order: its own `config`, the
`defaultConfig` of its controller, the global default, `const TrooperConfig()`. Set the
global default once in `main()`, before the first trooper is created:

```dart
void main() {
  TrooperConfig.setDefault(
    const TrooperConfig(timeToLive: Duration(minutes: 5)),
  );
  // ... create controllers and troopers afterwards
}
```

After the first trooper, mutation or controller field exists, `setDefault` throws a
`StateError`, so no trooper silently keeps an older default. Read the value with
`TrooperConfig.defaultConfig`; in tests, call `TrooperConfig.resetDefault()` in `tearDown`.
Defaults for one feature go on its controller: `TrooperController(defaultConfig: ...)`.

## Testing

Because Trooper has zero UI dependencies, testing controllers is straightforward:

```dart
test('fetches user and serves subsequent read from cache', () async {
  final api = MockApiService();
  final controller = UserController(api);
  await controller.initialize();

  // First read hits API
  final user1 = await controller.user[42].get(());
  expect(user1.name, 'Alice');
  expect(api.fetchCount, 1);

  // Second read hits L1 cache instantly
  final user2 = await controller.user[42].get(());
  expect(user2.name, 'Alice');
  expect(api.fetchCount, 1); // No second network call!

  await controller.dispose();
});
```

Concrete troopers are `final` classes and cannot be mocked with `implements`. Let the code
under test depend on `Accessor<T, P>` (or `KeyedAccessor`) and pass a `FakeAccessor` (or `FakeKeyedAccessor`) from
`package:trooper/testing.dart`, or test against a real controller with a fake API as
above.

## API Stability

From 1.0 on, `trooper` follows semantic versioning:

- Concrete troopers, configuration classes, `CacheStore` and the queues are `final`. New
  members can be added in minor releases.
- `TrooperController` and `StorageBackend` are meant to be extended, not implemented. New
  members can be added in minor releases, but no new method that a storage has to write.
- `TrooperLogger`, `Accessor`, `KeyedAccessor`, `Invalidatable` and `Clearable` are interfaces to
  implement. They stay unchanged within a major version; new capabilities come as separate
  interfaces.
- `TrooperEvent` and `TrooperException` can gain subtypes in minor releases.
- `trooper_bloc` re-exports `trooper` and always shares its major version.
- Public symbols are removed only in a major release, after being marked `@Deprecated` for
  at least one minor release. The deprecation message names the replacement, and the
  CHANGELOG lists every deprecation. See the [deprecation policy](https://github.com/ParceApp/trooper#versioning--deprecation).


## Architecture at a Glance (visualized by AI 🙃)

<p align="center">
  <img src="doc/trooper_architecture_flow.gif" alt="Trooper Architecture Flow" width="880"/>
</p>

## Ecosystem

- **`trooper`**: Core data-flow, caching, and state management engine (Pure Dart).
- **`trooper_flutter`**: Flutter bindings without BLoC. Planned, not available yet.
- **`trooper_bloc`**: First-class adapters for BLoC and Cubit.

## License

MIT (c) [ParceApp](https://parceapp.de)
