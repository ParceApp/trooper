# Changelog

All notable changes to this package are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this package follows
[Semantic Versioning](https://semver.org/).

## 1.0.0

First release of Trooper BLoC, the BLoC and Cubit integration for the Trooper reactive data-flow
framework. Requires Flutter 3.44, `trooper: ^1.0.0` and
`flutter_bloc: ^9.1.1`.
The public API is stable and follows semantic versioning (see "Versioning & Deprecation" in the repository README).

### BLoC and Cubit integration

* **`Tloc<Event extends TlocEvent, State>`**: BLoC base class that derives its state from
  Trooper sources.
* **`Tubit<State>`**: Cubit counterpart for state derivation without explicit events.
* **`TlocEvent`**: base class for domain events handled by a `Tloc`.

### Sources and derivation

* **`watch(accessor)`**: loads a resource and derives a new state whenever it changes. Takes only
  resources without an open parameter; fill it in with `withParams`:
  `watch(store.lectures[id].withParams((language: 'de')))`. A missing or wrong parameter is a compile error.
* **`observe(accessor)`**: derives a new state whenever a resource changes, but never loads it.
* **`unwatch(source)`**: stops watching a source, for example to follow another one.
* **`Watched<T>`**: synchronous view of a source (`state`, `hasData`, `isLoading`, `isError`,
  `dataOrNull`).
* **`matchSources`**: runs once for sources that change together, sees the same source states
  for the whole run, also after an `await`, and is replaced by a new run if newer data arrives.
* **`MatchResult`**: `handled` or `unhandled`. After `unhandled`, `onAnyError` or `onAnyLoading`
  is called. Exceptions in `matchSources` are reported to `onError` and passed to `onAnyError`.
* **Refresh without flicker**: `DataRefreshing` matches `DataLoaded` patterns.
* **`pause()` and `resume()`**: stop deriving states, then continue with the current data.
* **`rederive()`**: runs `matchSources` again.
* A derived state that equals the current one is not emitted, not even as the first state.
* `emit` of a closed `Tubit` or `Tloc` is ignored.

### Effects

* **`Effects<F>`**: mixin for a `Tloc`, `Tubit` or any bloc or cubit that emits one-off effects
  such as snackbars or navigation (`emitEffect`, `effects`).
* **`TlocEffectListener`**: widget that handles effects, with optional `listenWhen`. Follows the
  provider when it supplies another bloc.

### Testing

* **`package:trooper_bloc/testing.dart`** exports `FakeAccessor` and `FakeKeyedAccessor` from
  `package:trooper/testing.dart`.

### Packaging

* Re-exports `package:trooper/trooper.dart`; `trooper_bloc` always shares the major version
  of `trooper`. `flutter_bloc` is not re-exported: import
  `package:flutter_bloc/flutter_bloc.dart` for `BlocProvider`, `BlocBuilder` and `Emitter`.
