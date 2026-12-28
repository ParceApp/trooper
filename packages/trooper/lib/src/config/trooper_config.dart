import 'package:meta/meta.dart';
import 'package:trooper/src/config/query_conflict_policy.dart';
import 'package:trooper/src/config/retry_policy.dart';
import 'package:trooper/src/config/stale_policy.dart';

/// Configuration specifying caching, staleness, deduplication, conflict, timeout, and retry policies for a Trooper query.
final class TrooperConfig {
  /// Creates a [TrooperConfig] with customizable TTL, stale policy, conflict policy, deduplication and timeout.
  ///
  /// Defaults to standard Stale-While-Revalidate caching with 1 minute TTL, [QueryConflictPolicy.forward], and `deduplicate: true`.
  const TrooperConfig({
    this.timeToLive = const Duration(minutes: 1),
    this.stalePolicy = StalePolicy.keepStaleWhileRevalidate,
    this.conflictPolicy = QueryConflictPolicy.forward,
    this.deduplicate = true,
    this.refreshAfterChangeDependencies = true,
    this.refetchOnResume = true,
    this.refetchOnReconnect = true,
    this.refetchBeforeExpiry,
    this.timeout,
    this.retryPolicy,
  });

  /// Ephemeral configuration without caching (TTL = 0). Fetched data is not
  /// persisted either.
  ///
  /// Every read fetches. What is visible stays visible while it loads again and
  /// if that fails; use [StalePolicy.discardStaleOnRefresh] to hide it.
  const TrooperConfig.noCache({
    this.conflictPolicy = QueryConflictPolicy.forward,
    this.deduplicate = true,
    this.refreshAfterChangeDependencies = true,
    this.refetchOnResume = true,
    this.refetchOnReconnect = true,
    this.timeout,
    this.retryPolicy,
  }) : timeToLive = Duration.zero,
       refetchBeforeExpiry = null,
       stalePolicy = StalePolicy.keepStaleWhileRevalidate;

  /// How long cached data remains fresh before becoming stale.
  ///
  /// Limits fetched and streamed data only. Local state ([LocalTrooper],
  /// [KeyedLocalTrooper]) has no source to load it from again, so its persisted
  /// value stays until it is replaced, reset or invalidated.
  final Duration timeToLive;

  /// Strategy used when refreshing data.
  final StalePolicy stalePolicy;

  /// Policy controlling in-flight concurrent conflicts for the same query slot.
  ///
  /// Conflicts are queries with the same name and entity key but differing parameters, or when `forceRefresh: true` is requested.
  final QueryConflictPolicy conflictPolicy;

  /// Whether requests with identical parameters should be deduplicated (coalesced).
  ///
  /// When `true` (the default), subsequent callers requesting the same parameter while
  /// a request is in-flight share the ongoing [Future] instead of triggering redundant network calls.
  final bool deduplicate;

  /// Whether `didChangeDependencies()` should trigger a refresh directly after invalidating.
  final bool refreshAfterChangeDependencies;

  /// Whether `resume()` loads watched queries again whose data expired, e.g.
  /// while the app was in the background.
  ///
  /// Failed queries wait for `recover()` or the user, and values written with
  /// `set()` stay.
  final bool refetchOnResume;

  /// Whether `recover()` loads watched queries again whose data expired, in
  /// addition to the failed ones.
  final bool refetchOnReconnect;

  /// Loads watched queries again this long before their data expires, or never
  /// if `null` (the default).
  ///
  /// Choose it longer than a request usually takes, so that new data arrives
  /// before the old data expires. With [Duration.zero] the query loads when the
  /// data expires. It must be shorter than [timeToLive].
  ///
  /// ```dart
  /// const TrooperConfig(
  ///   timeToLive: Duration(minutes: 5),
  ///   refetchBeforeExpiry: Duration(seconds: 20),
  /// );
  /// ```
  ///
  /// The data stays visible as `DataRefreshing` meanwhile. Once it has expired,
  /// [stalePolicy] decides whether it stays until the response arrives.
  ///
  /// Every watched query and key sends one request per [timeToLive]. Nothing
  /// loads while nobody watches or after `pause()`. If loading fails, the query
  /// waits for `recover()` or the user; use [retryPolicy] for retries. Values
  /// written with `set()` stay, and streams and local state ignore it.
  final Duration? refetchBeforeExpiry;

  /// Optional maximum duration allowed for in-flight operations before throwing a [TrooperTimeoutException].
  final Duration? timeout;

  /// Optional automated retry strategy executed when operations fail.
  final RetryPolicy? retryPolicy;

  /// Whether caching is enabled (TTL > zero).
  ///
  /// When `false` (e.g. [TrooperConfig.noCache]):
  /// - Queries ([QueryTrooper], [KeyedQueryTrooper]): strictly bypasses L1 cache on reads and writes; fetches directly from the data source.
  /// - Streams ([StreamTrooper], [KeyedStreamTrooper]): incoming frames update the stream controller directly without writing to L1 cache.
  /// - Local state ([LocalTrooper], [KeyedLocalTrooper]): in-memory state is maintained in memory as the primary source of truth.
  bool get hasCache => timeToLive > Duration.zero;

  static TrooperConfig _default = const TrooperConfig();
  static bool _defaultLocked = false;

  /// The global default configuration, `const TrooperConfig()` unless
  /// [setDefault] replaced it.
  ///
  /// A trooper uses the first configuration that is set, in this order: its
  /// own `config`, the `defaultConfig` of its `TrooperController`, [defaultConfig],
  /// `const TrooperConfig()`.
  static TrooperConfig get defaultConfig => _default;

  /// Sets the global default configuration (see [defaultConfig]).
  ///
  /// Call it once in `main()`, before the first trooper, mutation or
  /// controller field is created. Afterwards it throws a [StateError], because
  /// troopers created earlier would keep the old default.
  ///
  /// ```dart
  /// void main() {
  ///   TrooperConfig.setDefault(
  ///     const TrooperConfig(timeToLive: Duration(minutes: 5)),
  ///   );
  ///   runApp(const App());
  /// }
  /// ```
  static void setDefault(TrooperConfig config) {
    if (_defaultLocked) {
      throw StateError(
        'TrooperConfig.setDefault() was called after the first trooper was '
        'created, which keeps the previous default. Call '
        'TrooperConfig.setDefault() in main() before creating any trooper, '
        'mutation or controller field.',
      );
    }
    _default = config;
  }

  /// Restores `const TrooperConfig()` as the global default and allows
  /// [setDefault] again. Only for tests, e.g. in `tearDown`.
  @visibleForTesting
  static void resetDefault() {
    _default = const TrooperConfig();
    _defaultLocked = false;
  }

  /// Marks the global default as used, so [setDefault] throws from now on.
  @internal
  static void lockDefault() => _defaultLocked = true;

  /// Returns [config], or the global default if it is `null`, and locks the
  /// global default.
  @internal
  static TrooperConfig resolve(TrooperConfig? config) {
    lockDefault();
    return (config ?? _default).._checkRefetch();
  }

  void _checkRefetch() {
    final lead = refetchBeforeExpiry;
    if (lead == null || !lead.isNegative && lead < timeToLive) return;
    throw ArgumentError.value(
      lead,
      'refetchBeforeExpiry',
      'Must be at least zero and shorter than the timeToLive of $timeToLive, '
          'otherwise new data would load again at once',
    );
  }

  /// Creates a copy of this config with updated properties.
  TrooperConfig copyWith({
    Duration? timeToLive,
    StalePolicy? stalePolicy,
    QueryConflictPolicy? conflictPolicy,
    bool? deduplicate,
    bool? refreshAfterChangeDependencies,
    bool? refetchOnResume,
    bool? refetchOnReconnect,
    Duration? refetchBeforeExpiry,
    Duration? timeout,
    RetryPolicy? retryPolicy,
  }) => TrooperConfig(
    timeToLive: timeToLive ?? this.timeToLive,
    stalePolicy: stalePolicy ?? this.stalePolicy,
    conflictPolicy: conflictPolicy ?? this.conflictPolicy,
    deduplicate: deduplicate ?? this.deduplicate,
    refreshAfterChangeDependencies:
        refreshAfterChangeDependencies ?? this.refreshAfterChangeDependencies,
    refetchOnResume: refetchOnResume ?? this.refetchOnResume,
    refetchOnReconnect: refetchOnReconnect ?? this.refetchOnReconnect,
    refetchBeforeExpiry: refetchBeforeExpiry ?? this.refetchBeforeExpiry,
    timeout: timeout ?? this.timeout,
    retryPolicy: retryPolicy ?? this.retryPolicy,
  );
}
