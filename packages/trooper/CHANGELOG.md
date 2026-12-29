# Changelog

All notable changes to this package are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this package follows
[Semantic Versioning](https://semver.org/).

## 1.0.0

First release of Trooper, a reactive data-flow and caching framework for Dart.
The public API is stable and follows semantic versioning: public symbols are deprecated for at
least one minor release before they are removed in the next major release
(see "Versioning & Deprecation" in the repository README).

### Building blocks

* **`QueryTrooper<T, P>`**: asynchronous reads with L1/L2 caching, stale-while-revalidate
  refresh and request deduplication.
* **`KeyedQueryTrooper<K, T, P>`**: queries partitioned by an entity key `K` (ID, slug, …),
  with batch reads (`getAll`, `getMany`) and per-key invalidation.
* **`LocalTrooper<T>`** and **`KeyedLocalTrooper<K, T>`**: reactive in-memory state with
  optional persistence and batch operations (`setAll`, `updateAll`, `resetKeys`).
* **`StreamTrooper<T, P>`** and **`KeyedStreamTrooper<K, T, P>`**: push streams (WebSockets,
  SSE, event buses) mapped into `StatefulData`, with connection control (`connect`,
  `disconnect`, `connectKeys`, `disconnectKeys`) and `fromStream` constructors.
* **`TrooperMutation<T, P>`**: commands executed in FIFO order with declarative cache
  invalidation (`invalidateOnSuccess`) and cooperative cancellation.
* **`LoadMore<TPage, F, PP>`**: infinite-scroll decorator over a page query with
  `fetchNextPage()`, `retryNextPage()` and `hasNextPage`; `LoadMoreData.items` flattens list
  pages. If the page query is persisted, the feed starts with the stored first page.
* **Accessors**: read-only facades `Accessor<T, P>` and `KeyedAccessor<K, T, P>` for UI layers
  and tests (`trooper.accessor`, `keyed[key]`). `accessor.withParams(parameter)`
  binds the parameter.
* **Test doubles**: `FakeAccessor` and `FakeKeyedAccessor` in `package:trooper/testing.dart`.

### Controller

* **`TrooperController`**: groups the troopers of a feature and shares cache, queues and
  telemetry between them. Factories: `query`, `cancellableQuery`, `keyedQuery`,
  `cancellableKeyedQuery`, `local`, `keyedLocal`, `keyedLocalBuilder`, `stream`,
  `keyedStream`, `mutation`, `cancellableMutation`, `loadMore`.
* **Lifecycle**: `initialize`, `pause`, `resume`, `recover`, `didChangeDependencies` and
  `dispose` propagate to all managed children; subclasses hook in through `onInit`,
  `onPause`, `onResume`, `onRecover`, `onDependenciesChanged` and `onDispose`.
* **`resume()` and `recover()`** load watched queries again whose data has expired
  (`refetchOnResume`, `refetchOnReconnect`); `recover()` also retries failed ones.
* **`TrooperConfig.refetchBeforeExpiry`** loads watched queries again shortly before their data
  expires. The side effect `onExpired` runs when visible data expires.
* **`clear()`** deletes cached and persisted data without loading it again, for example on
  logout. It exists on the controller and on every trooper; own classes implement `Clearable`.
* **`invalidate()`** marks data as out of date and loads it again if it is watched. Local
  troopers ignore it, because their value cannot be loaded again; `clear()` returns them to
  their initial value.

### State model

* **`StatefulData<T>`**: sealed hierarchy for pattern matching: `DataInitial`, `DataLoading`,
  `DataLoaded`, `DataRefreshing`, `DataError` (with `staleData`).
* **Zero-flicker refresh**: `DataRefreshing<T>` extends `DataLoaded<T>`, so UIs keep showing
  data during background refreshes.

### Configuration

* **`TrooperConfig`**: `timeToLive`, `stalePolicy`, `conflictPolicy`, `deduplicate`,
  `refreshAfterChangeDependencies`, `timeout` and `retryPolicy`;
  `TrooperConfig.noCache()` for uncached reads.
* **Global default**: `TrooperConfig.setDefault(config)` sets an app-wide default once in
  `main()`, before the first trooper is created; `TrooperConfig.defaultConfig` reads it and
  `TrooperConfig.resetDefault()` restores it in tests. A trooper uses its own `config`, then
  the controller's `defaultConfig`, then the global default, then `const TrooperConfig()`.
* **`QueryConflictPolicy`**: `forward` (default; a newer request for the same
  parameter takes over the callers of the older one, requests for other parameters finish for
  their own callers),
  `cancel` (superseded callers receive a `TrooperCancelledException`) and `parallel`
  (requests run side by side; only the newest response reaches stream, cache and storage).
* **`StalePolicy`**: `keepStaleWhileRevalidate` and `discardStaleOnRefresh`. The latter does
  not show old data while loading or next to an error. `TrooperConfig.noCache()` stores nothing,
  but keeps visible data on screen.
* **`RetryPolicy`**: `none()`, `immediate()`, `linear()` and `exponential()` with `maxDelay`,
  `retryWhen` and `jitter` (default `0.5`, so failing clients do not retry in lockstep).

### Caching and persistence

* **`CacheStore`**: L1 cache with time-to-live, optional periodic eviction
  (`evictionInterval`) and an optional size limit with least-recently-used eviction
  (`maxEntries`).
* **`releaseUnwatchedKeys`** on keyed queries and streams drops the in-memory state of keys
  without listeners, while cache and storage are kept.
* **`StorageBackend`**: base class for L2 persistence (`read`, `write`, `delete`,
  `getAllKeys`), with `InMemoryStorageBackend` for tests.
* **`persist:`** on every trooper stores its data across restarts:
  `persist: storage.json(User.fromJson)`. It bundles storage and conversion, so neither can be
  forgotten. The model implements **`Persistable<User>`**; a missing `toJson`, `fromJson` or
  storage and a wrong type are errors in the editor and at compile time. Debug builds also check
  that `fromJson` restores what `toJson` stores. Also `jsonList`, `jsonMap`,
  `jsonWith`, `enumeration`, `string`, `integer`, `doublePrecision`, `boolean` and `dateTime`.
* **`TrooperCodec`**: for any other format, with `Persistence.to(storage, codec)`. Built-in
  codecs (`string`, `integer`, `doublePrecision`, `boolean`, `dateTime`, `model`, `json`,
  `enumeration`, `list`, `map`) and `custom`.
* **Persisted local state** never expires, stores `null`, is restored by `initialize()` and
  survives failed or unreadable reads.
* **`storage.clear()`** for a logout: empties the troopers on this storage at once, cancels their
  requests and deletes everything they persisted, also in earlier sessions.
  **`storage.scope('device')`** is a part of the storage that stays, with a `clear()` of its own.
  **`TrooperController(clearWith: storage)`** includes troopers without `persist:`.
* **Stable storage format**: entries are stored in `StorageEnvelope` v1 under versioned keys
  (`trooper:1:<namespace>:<parameter>[:<key>]`). Entries in an unknown format are discarded
  and fetched again; parameters without a stable `toString()` are not persisted
  (`QueryKey.hasStableStorageKey`). Timestamps are in UTC, so entries survive a change of the
  time zone.
* **Invalidation**: `invalidate()`, `invalidateKey()`, `removeKey()` and `clear()` remove
  cached and persisted entries, including entries written in earlier sessions. Watched queries
  and streams load again after `invalidate()` and keep the old data visible until then.
* **Sensitive data**: the README section "Persistence & Sensitive Data" shows how to encrypt
  persisted values with a `StorageBackend` decorator.

### Concurrency and resilience

* **`TrooperQueryQueue`**: coalesces identical in-flight reads into one request and applies
  the conflict policy.
* **`TrooperMutationQueue`**: sequential FIFO execution of write operations. A mutation may
  await another one of the same queue.
* **`TrooperCancelToken`**: cooperative cancellation for fetches and mutations; a cancelled
  mutation never reports success.
* **Timeouts and retries** per trooper through `TrooperConfig`.

### Errors and lifecycle guarantees

* **`TrooperException`** with `TrooperCancelledException`, `TrooperTimeoutException`,
  `TrooperStorageException` and `TrooperCodecException`.
* **After `dispose()`** reading, writing, emitting, connecting and executing throw a
  `StateError`; snapshots return the last state and cleanup calls are no-ops. `dispose()` is
  idempotent.
* **Callback errors** from side effects (`onData`, `onError`, `onSuccess`, …) and cancel-token
  listeners are reported to the current `Zone` without affecting the request.
* **Persistence errors** are reported as `PersistenceErrorEvent`; Trooper falls back to a
  fresh fetch.

### Observability

* **`TelemetryHub`**: structured events (`RequestStartedEvent`, `RequestCompletedEvent`,
  `RequestErrorEvent`, `CacheHitEvent`, `SWRTriggeredEvent`, `CacheInvalidatedEvent`,
  `DataSetEvent`, `PersistenceErrorEvent`); without a listener, the hot paths skip event
  creation entirely.
* **`TrooperLogger`** and **`ConsoleTrooperLogger`**: pluggable logging; query parameters and
  keys are masked by default (`logParameters: true` prints them).

### Platforms

* Pure Dart without Flutter dependencies; runs on the Dart VM, the web (dart2js and dart2wasm)
  and in Flutter apps.
