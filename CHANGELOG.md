# Changelog

All notable changes to the Trooper monorepo are documented in this file. The format is based
on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and both packages follow
[Semantic Versioning](https://semver.org/).

Details per package:

- [`packages/trooper/CHANGELOG.md`](packages/trooper/CHANGELOG.md)
- [`packages/trooper_bloc/CHANGELOG.md`](packages/trooper_bloc/CHANGELOG.md)

## [Unreleased]

### Changed

- **`trooper`** (breaking): `persist:` replaces `codec:`, `TrooperConfig(storage: ...)` and
  `TrooperController(defaultStorage: ...)`. What a trooper needs to persist its data is now
  checked in the editor and at compile time. To migrate, let the model implement
  `Persistable<User>`, give the controller a storage and replace

  ```dart
  codec: TrooperCodec.json(fromJson: ..., toJson: ...),
  config: TrooperConfig(storage: storage),
  ```

  with `persist: storage.json(User.fromJson)`, or `codec: TrooperCodec.string` with
  `persist: storage.string`. Stored entries stay readable, except for those of parameters that
  are positional records or have a named field that is `null`: they get a new key and are loaded
  again.
- **`trooper`** (breaking): a storage extends `StorageBackend` instead of implementing it:
  `final class MyStorage extends StorageBackend`. The analyzer now reports a storage with its own
  `clear()`, which would replace the one for a logout.
- **`trooper`**: `TrooperCodec.boolean` rejects any text other than `true` and `false` instead of
  reading it as `false`. The `list` and `map` codecs store models as JSON instead of JSON inside
  strings; entries in the old form stay readable.

### Added

- **`trooper`**: `storage.clear()` for a logout. It empties the troopers on this storage at once,
  cancels their requests and deletes everything they persisted, also for troopers that were not
  used since the app started. `storage.scope('device')` is a part of the storage that stays, and
  `TrooperController(clearWith: storage)` includes troopers without `persist:`.
- **`trooper`**: debug builds check that `fromJson` restores what `toJson` stores, and report data
  that cannot be stored as an uncaught error.

### Fixed

- **`trooper`**: persisted local state no longer expires with `timeToLive`, is restored by
  `initialize()`, can be `null` and survives failed or unreadable reads.
- **`trooper`**: writes and deletes of one key reach the storage in order, and `invalidate()`
  waits for running writes. Two parameters no longer share a storage key. A storage call that
  hangs no longer blocks `get()` and later writes.
- **`trooper`**: a stored `DateTime` and the expiry of an entry keep their moment when the time
  zone of the device changes.
- **`trooper`**: `setAsync` and `setKeyAsync` throw if the value cannot be stored for this
  key, instead of reporting success.
- **`trooper`**: `LocalTrooper.set` and `KeyedLocalTrooper.setKey` now end hydration. A storage
  read that is running, or would start later, can no longer overwrite the value or delete it
  from storage. `clear` and `removeKey` discard a running read too. Concurrent reads apply the
  stored value once instead of once per read. To build a value from persisted state, await `get`
  or `getKey` first.

## [1.0.0] - 2026-10-19

First release of `trooper` 1.0.0 and `trooper_bloc` 1.0.0 with a stable public API.

### Added

- **`trooper`**: reactive data-flow and caching framework for Dart: queries, local state,
  push streams and mutations (each also keyed by entity), `TrooperController`, L1/L2 caching
  with stale-while-revalidate, request coalescing, conflict policies, retries with jitter,
  timeouts, cooperative cancellation, pagination (`LoadMore`) and telemetry.
- **`trooper_bloc`**: `Tloc` and `Tubit` that derive BLoC/Cubit state from Trooper sources
  with snapshot locking and microtask batching, presentation `Effects`, and `FakeAccessor`
  for tests.
- **Release tooling**: deprecation policy (README section "Versioning & Deprecation") and the
  `API baseline` CI job (`.github/workflows/api-baseline.yml`), which fails when the public
  API differs from `docs/api/`.
