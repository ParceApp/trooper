# Trooper Monorepo

[![CI](https://github.com/ParceApp/trooper/actions/workflows/ci.yml/badge.svg)](https://github.com/ParceApp/trooper/actions/workflows/ci.yml)
[![Dart SDK](https://img.shields.io/badge/Dart-3.12%2B-blue.svg)](https://dart.dev)
[![Flutter](https://img.shields.io/badge/Flutter-3.47%2B-02569B.svg)](https://flutter.dev)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

An architectural blueprint and high-performance reactive data-flow framework for Dart and Flutter. Trooper delivers deterministic multi-tier caching, zero-flicker Stale-While-Revalidate (SWR) background updates, request coalescing, push streams, commands, snapshot-locking, and first-class BLoC/Cubit state derivation.

```text
       ┌─────────────────────────────────────────────────────────────┐
       │                       INBOUND PORTS                         │
       │   Flutter UI (BlocBuilder, TlocEffectListener) │ CLI/Tests  │
       └──────────────────────────────┬──────────────────────────────┘
                                      │
                                      ▼
       ┌─────────────────────────────────────────────────────────────┐
       │                    PRESENTATION LAYER                       │
       │                 trooper_bloc (Tloc / Tubit)                 │
       │     (Reactive derivation, snapshot-locking, effects)        │
       └──────────────────────────────┬──────────────────────────────┘
                                      │ (Watches Accessors)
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
       └──────────────────────────────┬──────────────────────────────┘
                                      │
                                      ▼
       ┌─────────────────────────────────────────────────────────────┐
       │                      OUTBOUND ADAPTERS                      │
       │     REST API   │   GraphQL   │   WebSockets   │   Disk L2   │
       └─────────────────────────────────────────────────────────────┘
```



## Start here

| You are | Read |
| :--- | :--- |
| New to Dart state management | [Getting started](docs/guide/getting-started.md) |
| Comfortable with Flutter and BLoC | [Team architecture: API, data, state, UI](docs/guide/team-architecture.md) |
| Building a large app | [Performance and freshness](docs/guide/performance-and-freshness.md) |

Trooper gives a team one clear seam between each layer: the API layer talks to the server,
a `TrooperController` decides what is cached and how fresh it is, a `Tubit` or `Tloc` turns
data states into screen states, and widgets only render those.

## Workspace Packages

This repository is a Dart 3.12+ workspace:

| Directory | Package | Description |
|---|---|---|
| [`packages/trooper`](packages/trooper) | `trooper` | Core pure Dart engine: multi-tier caching (L1/L2), zero-flicker SWR, request coalescing, push streams, mutations, and controllers |
| [`packages/trooper_bloc`](packages/trooper_bloc) | `trooper_bloc` | High-performance Flutter BLoC and Cubit integration (`Tloc`, `Tubit`), snapshot-locking, microtask batching, and presentation effects. Re-exports 100% of `trooper` |
| [`packages/trooper_flutter`](packages/trooper_flutter) | `trooper_flutter` | Flutter widgets that need no other state management package: `TrooperBuilder`, `TrooperScope`, mutations, endless lists, pause and resume with the app. Re-exports 100% of `trooper` |



## AI Agent Skills (labs.dart.dev Standard)

Both packages bundle official AI Agent Skills compatible with the Dart Agent Skills ecosystem (`labs.dart.dev`):

- **Core Data-Flow**: [`packages/trooper/skills/trooper-reactive-data-flow/SKILL.md`](packages/trooper/skills/trooper-reactive-data-flow/SKILL.md)
  Guidance on queries, SWR, caches, push streams, mutations, parameters, and controllers.
- **BLoC State Management**: [`packages/trooper_bloc/skills/trooper-bloc-state-management/SKILL.md`](packages/trooper_bloc/skills/trooper-bloc-state-management/SKILL.md)
  Guidance on `Tloc`, `Tubit`, `watch()`, `matchSources()`, snapshot-locking, presentation `Effects`, and unit testing with `FakeAccessor`.



## Core Framework Highlights

- **Predictable Single-Slot State Container**: Every Trooper manages a single logical state slot (or one slot per key `K`, such as an ID), avoiding multi-dimensional cache explosions.
- **Zero-Flicker SWR Guarantee**: `DataRefreshing<T>` extends `DataLoaded<T>`, ensuring existing cached data remains visible to UI widgets during background fetches without layout jumps.
- **Request Coalescing & Stampede Protection**: 50 concurrent requests for the same query slot share a single network invocation via `TrooperQueryQueue`.
- **Snapshot-Locking in BLoC**: In `trooper_bloc`, source states are frozen at the start of derivation cycles, preventing state tearing during asynchronous operations.
- **Microtask Batching**: Multiple simultaneous source updates within the same event loop coalesce into a single UI transition.
- **One-Off Presentation Effects**: `Effects<F>` mixin and `TlocEffectListener` handle snackbars, dialogs, and navigation cleanly without state pollution.
- **Conflict Policies**: Declarative conflict handling via `QueryConflictPolicy.forward`, `QueryConflictPolicy.cancel`, or `QueryConflictPolicy.parallel`.
- **Resilience**: Configurable exponential/linear `RetryPolicy` and granular request timeouts with `TrooperConfig(timeout: ...)`.
- **Batch Operations**: First-class bulk operations across all keyed variants (`getAll`, `setAll`, `updateAll`, `resetKeys`, `connectKeys`, `disconnectKeys`).
- **Telemetry & DevTools**: Structured, zero-allocation diagnostic events dispatched via `TelemetryHub`.
- **Multi-Tier Persistence**: In-memory L1 cache (`CacheStore`) paired with pluggable L2 disk storage (`StorageBackend`) and `StorageEnvelope`.



## Quickstart

> Trooper is not on pub.dev yet. Until it is, use the git dependencies shown in
> [Getting started](docs/guide/getting-started.md#1-add-the-package) (`trooper`) and
> [Team architecture](docs/guide/team-architecture.md#install) (`trooper_bloc`) instead of
> the version constraints below.

### Option A: Pure Dart / Backend / CLI (`trooper`)

#### 1. Add Dependency
```yaml
dependencies:
  trooper: ^1.0.0
```

#### 2. Define a Feature Controller
```dart
import 'package:trooper/trooper.dart';

class ArticleController extends TrooperController {
  ArticleController(this._api);

  final ApiService _api;

  // Single cached query with SWR and exponential retries
  late final feed = query<List<Article>, ()>(
    namespace: 'articles_feed',
    fetch: (_) => _api.getLatestArticles(),
    config: const TrooperConfig(
      timeToLive: Duration(minutes: 5),
      retryPolicy: RetryPolicy.exponential(maxRetries: 3),
      timeout: Duration(seconds: 10),
    ),
  );

  // Keyed query for individual articles partitioned by ID
  late final article = keyedQuery<int, Article, ()>(
    namespace: 'article_detail',
    fetch: (id, _) => _api.getArticle(id),
    config: const TrooperConfig(timeToLive: Duration(hours: 1)),
  );

  // Command mutation that invalidates the feed upon success
  late final publish = mutation<Article, ({String title, String body})>(
    namespace: 'publish_article',
    action: (param) => _api.createArticle(param.title, param.body),
    invalidateOnSuccess: [this],
  );
}
```

#### 3. Consume in Application
```dart
// Fetch cached or fresh data (P is `()`, so pass the empty record)
final articles = await controller.feed.get(());

// React to state changes via pattern matching
controller.feed.watch(initialParameter: (), eager: true).listen((state) {
  switch (state) {
    case DataInitial():
      print('Idle');
    case DataLoading():
      print('Initial loading...');
    case DataRefreshing(:final data):
      print('Revalidating in background, showing ${data.length} articles');
    case DataLoaded(:final data):
      print('Loaded: ${data.length} articles');
    case DataError(:final error):
      print('Error: $error');
  }
});
```



### Option B: Flutter + BLoC (`trooper_bloc`)

When using Flutter, depend on `trooper_bloc`. It re-exports 100% of `package:trooper/trooper.dart` and always shares its major version, so one dependency is enough. It does not re-export `flutter_bloc` or `dart:async`; import those yourself where you need `BlocProvider`, `Emitter` or `FutureOr`:

#### 1. Add Dependency
```yaml
dependencies:
  trooper_bloc: ^1.0.0
```

#### 2. Implement `Tloc`
```dart
import 'dart:async';
import 'package:trooper_bloc/trooper_bloc.dart';

sealed class FeedEvent extends TlocEvent {
  const FeedEvent();
}

final class RefreshFeedRequested extends FeedEvent {
  const RefreshFeedRequested();
}

sealed class FeedState {
  const FeedState();
}

final class FeedLoadingState extends FeedState {
  const FeedLoadingState();
}

final class FeedLoadedState extends FeedState {
  const FeedLoadedState({required this.articles, required this.isRefreshing});
  final List<Article> articles;
  final bool isRefreshing;
}

final class FeedErrorState extends FeedState {
  const FeedErrorState(this.error);
  final Object error;
}

class FeedTloc extends Tloc<FeedEvent, FeedState> {
  FeedTloc(this._controller) : super(const FeedLoadingState());

  final ArticleController _controller;
  late final _feed = watch(_controller.feed, eager: true);

  @override
  List<Watched<Object?>> get sources => [_feed];

  @override
  FutureOr<MatchResult> matchSources(Emit<FeedState> emit) {
    switch (_feed.state) {
      case DataLoaded(:final data, :final isRefreshing):
        emit(FeedLoadedState(articles: data, isRefreshing: isRefreshing));
        return .handled;
      default:
        return .unhandled;
    }
  }

  @override
  void onAnyLoading(Emit<FeedState> emit) => emit(const FeedLoadingState());

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<FeedState> emit) =>
      emit(FeedErrorState(error));

  @override
  void handlers() {
    on<RefreshFeedRequested>((event, emit) async {
      await _controller.feed.refresh(());
    });
  }
}
```

#### 3. Render in Flutter UI
```dart
class FeedView extends StatelessWidget {
  const FeedView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Articles')),
      body: BlocBuilder<FeedTloc, FeedState>(
        builder: (context, state) => switch (state) {
          FeedLoadingState() => const Center(child: CircularProgressIndicator()),
          FeedErrorState(:final error) => Center(child: Text('Error: $error')),
          FeedLoadedState(:final articles, :final isRefreshing) => RefreshIndicator(
            onRefresh: () async {
              context.read<FeedTloc>().add(const RefreshFeedRequested());
            },
            child: ListView.builder(
              itemCount: articles.length,
              itemBuilder: (context, index) => ListTile(
                title: Text(articles[index].title),
                subtitle: isRefreshing && index == 0 ? const Text('Refreshing...') : null,
              ),
            ),
          ),
        },
      ),
    );
  }
}
```



## Architecture at a Glance (visualized by AI 🙃)
<p align="center">
  <img src="packages/trooper/doc/trooper_architecture_flow.gif" alt="Trooper Architecture Flow" width="880"/>
</p>



## Developer Workflow

This workspace supports standard Dart and Flutter commands from the repository root:

```bash
# 1. Resolve dependencies across all workspace packages
flutter pub get

# 2. Run static analysis (0 errors, 0 warnings, 0 lints)
dart analyze

# 3. Format code
dart format .

# 4. Run pure Dart test suite (trooper)
dart test packages/trooper

# 5. Run Flutter BLoC test suite (trooper_bloc)
flutter test packages/trooper_bloc

# 6. Check that documented code matches the tested sources
dart run tool/docs/check_snippets.dart

# 7. Run benchmarks
dart run packages/trooper/benchmark/trooper_benchmark.dart
```



## Documentation Links

- **Core Package**: [`packages/trooper/README.md`](packages/trooper/README.md)
- **BLoC Integration**: [`packages/trooper_bloc/README.md`](packages/trooper_bloc/README.md)
- **Agent Skill: Core Data-Flow**: [`packages/trooper/skills/trooper-reactive-data-flow/SKILL.md`](packages/trooper/skills/trooper-reactive-data-flow/SKILL.md)
- **Agent Skill: BLoC Management**: [`packages/trooper_bloc/skills/trooper-bloc-state-management/SKILL.md`](packages/trooper_bloc/skills/trooper-bloc-state-management/SKILL.md)
- **Versioning & Deprecation**: [policy](#versioning--deprecation)
- **Public API Baseline**: [`docs/api/README.md`](docs/api/README.md)
- **Changelogs**:
  - [`packages/trooper/CHANGELOG.md`](packages/trooper/CHANGELOG.md)
  - [`packages/trooper_bloc/CHANGELOG.md`](packages/trooper_bloc/CHANGELOG.md)



## Versioning & Deprecation

`trooper` and `trooper_bloc` follow [semantic versioning](https://semver.org/) from 1.0.0 on.
The public API is everything exported from `package:trooper/trooper.dart`,
`package:trooper_bloc/trooper_bloc.dart` and `package:trooper_bloc/testing.dart`, except
members annotated `@internal`. Its current state is recorded in [`docs/api/`](docs/api/README.md).

**Rules**

1. **Deprecate before removing.** A public symbol is removed or changed incompatibly only in a
   major release, after it was marked `@Deprecated` in at least one minor release of the
   previous major version.
2. **Say how to migrate.** The deprecation message names the replacement, gives a short reason
   and the version since which the symbol is deprecated:

   ```dart
   @Deprecated(
     'Use clear() instead. '
     'resetAll() only cleared memory and left persisted data behind. '
     'This feature was deprecated after v1.3.0.',
   )
   void resetAll() => clear();
   ```

   If there is no replacement, the message says so and explains why the symbol goes away.
3. **Offer an automatic migration.** Where possible, a deprecation ships with a
   [data-driven fix](https://github.com/flutter/flutter/blob/main/docs/contributing/Data-driven-Fixes.md)
   in `lib/fix_data/`, so users can migrate with `dart fix --apply`.
4. **Keep it working.** A deprecated symbol behaves as before until it is removed. It may
   delegate to its replacement.
5. **List it in the CHANGELOG.** The deprecating release lists the symbol under
   `### Deprecated`; the major release that removes it lists it under `### Removed`.
6. **Both packages together.** `trooper_bloc` re-exports `trooper` and shares its major
   version. A symbol deprecated in `trooper` is deprecated for `trooper_bloc` users too and is
   removed from both in the same major release.

**No deprecation period is needed for**

- members annotated `@internal` and code under `lib/src/` that is not exported,
- new subtypes of `TrooperEvent` and `TrooperException` (switches over them need a default case),
- new members on `final` classes and on classes meant to be extended (`TrooperController`,
  `Tloc`, `Tubit`, `TlocEvent`),
- fixes for behavior that contradicts the documentation (listed under `### Fixed`).

The [API baseline check](docs/api/README.md) shows every API change in a pull request.
Deprecating a symbol changes its `isDeprecated` flag in the baseline; removing one is only
allowed in a major release whose CHANGELOG lists the removal.



## Contributing

We welcome contributions, bug reports, and pull requests!

1. Fork the repository and create your feature branch.
2. Run the commands of the [developer workflow](#developer-workflow). CI runs the same
   checks, on the oldest and newest supported Flutter version.
3. Submit a Pull Request.



## License

This project is licensed under the MIT License: see the [`LICENSE`](LICENSE) file for details.
