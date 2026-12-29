# Performance and freshness

Fresh data and little work pull in different directions. These are the settings that decide
where your app sits. All of them belong in the data layer.

## How old may data be?

| Data | Setting |
| :--- | :--- |
| Rarely changes (categories, profile) | `TrooperConfig(timeToLive: Duration(hours: 1))` |
| Changes while the user looks at it | a short `timeToLive` with `refetchBeforeExpiry` |
| Must never be old (balance, stock) | `TrooperConfig.noCache()`: every read asks the server |
| Pushed by the server | `stream(...)` or `keyedStream(...)` instead of a query |

By default a cached value is not refreshed by a timer. When its time to live has passed, the
next `get`, a new watcher or `controller.resume()` sees that it is stale. With the default
`StalePolicy.keepStaleWhileRevalidate` the old value stays visible while it loads in the
background, and also if that fails. `discardStaleOnRefresh` hides it instead.

To load while the user keeps looking at the screen, set
[`refetchBeforeExpiry`](../../packages/trooper/README.md#freshness-on-an-open-screen).

## After a write

Use `invalidateOnSuccess` on the mutation. Invalidate the narrowest thing that became wrong:
one query rather than the whole controller. `invalidate` loads again what someone watches, and
the old data stays visible until then. Everything else loads when it is needed. Do not call
`refresh` as well, that would send a second request.

## Do not do the same work twice

- Identical requests that are in flight at the same time are shared (`deduplicate`, on by
  default). This only works if callers use the same trooper, so share one controller per
  feature.
- When parameters change quickly (search as you type), `QueryConflictPolicy` decides what
  happens to the older request: `forward` (default), `cancel` or `parallel`. Use
  `cancellableQuery` if the HTTP client can abort.

## Bound memory

Nothing is bounded by default. For key spaces that grow (chat rooms, detail pages), set
`releaseUnwatchedKeys: true` on the keyed trooper and give the controller a
`CacheStore(maxEntries: ...)`. See
[memory bounds](../../packages/trooper/README.md#memory-bounds).

## Slow and unreliable networks

Set `timeout` and `retryPolicy`, and limit `retryWhen` to errors that can succeed on a second
try. Retrying a `404` only costs time and battery.

## Lists

Use [`loadMore`](../../packages/trooper/README.md#pagination) for infinite scrolling, and a
keyed query when each row has its own detail data. With `persist:` and a `timeToLive` on the
page query, the list starts with its stored first page, also without a network.

## Rebuild less

- Emit screen states that implement `==`, or use `equatable`, so BLoC can skip identical
  states.
- Watch in the `Tubit` only what the screen shows.
- Several sources that change in the same event loop turn are combined into one derivation.

## Measure

`TelemetryHub.global.registerLogger(ConsoleTrooperLogger())` shows cache hits, misses and
request durations. The benchmarks in
[`packages/trooper/benchmark`](../../packages/trooper/benchmark) measure the engine itself,
not your app.
