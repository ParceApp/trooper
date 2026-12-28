import 'package:trooper/src/error/trooper_exception.dart';

/// Defines how in-flight conflicts for the same query slot are resolved.
///
/// A conflict occurs when a query request is triggered while a prior request for the
/// same query slot (identified by query name and entity key) is still in-flight, AND:
/// - Parameters differ (`paramA != paramB`), OR
/// - `forceRefresh: true` was explicitly requested, OR
/// - Deduplication is disabled (`deduplicate: false`).
///
/// When parameters match and `forceRefresh` is false, requests are deduplicated by default
/// without triggering a conflict.
///
/// Under every policy a caller receives data for the parameter it asked for, or an
/// error, but never data of another parameter.
///
/// ### Overview of Conflict Policies
///
/// | Policy | Network Action | Prior Caller Future | Stream & Cache | Primary Use Case |
/// |---|---|---|---|---|
/// | [cancel] | Aborted via token | Throws [TrooperCancelledException] | Receives latest data | Strict cancellation, search fields |
/// | [forward] | Same parameter: aborted. Other parameter: continues | Same parameter: receives new data. Other parameter: its own data | Receives latest data | Reactive UI, filter changes, pagination |
/// | [parallel] | Continues running | Receives its own data | Protected by sequence-ID | Independent file exports, batch computations |
///
/// ### Example Configuration
/// ```dart
/// // In TrooperConfig:
/// const config = TrooperConfig(
///   conflictPolicy: QueryConflictPolicy.forward,
///   deduplicate: true,
/// );
/// ```
enum QueryConflictPolicy {
  /// Aborts the ongoing in-flight request and signals cancellation to the prior caller.
  ///
  /// ### Behavior:
  /// - **Network**: The prior request's `TrooperCancelToken` is cancelled immediately,
  ///   saving server processing and bandwidth.
  /// - **Prior Caller**: The [Future] of the prior caller completes with a [TrooperCancelledException].
  /// - **New Request**: Executes fresh and emits its result to the cache and reactive stream.
  ///
  /// ### Use Cases:
  /// - Search autocompletion (typeahead) where obsolete queries must be aborted and callers
  ///   explicitly want to catch cancellation.
  /// - User navigation where leaving a view strictly invalidates ongoing tasks.
  ///
  /// ```dart
  /// // First query cancelled; second query completes normally:
  /// try {
  ///   final f1 = query.get((search: 'flutt'));
  ///   final f2 = query.get((search: 'flutter'));
  ///   await f1; // Throws TrooperCancelledException!
  /// } on TrooperCancelledException {
  ///   // Handle cancelled search
  /// }
  /// ```
  cancel,

  /// Hands callers over to a newer request for the same data, and lets requests
  /// for other data finish for their own callers.
  ///
  /// This is the recommended default for reactive user interfaces.
  ///
  /// ### Behavior:
  /// - **Same parameter** (after `forceRefresh` or with `deduplicate: false`): the
  ///   prior request's `TrooperCancelToken` is cancelled, and its caller receives the
  ///   result or error of the new request. The outcome of the prior request never
  ///   reaches the stream or cache, even if it ignores its token.
  /// - **Another parameter**: both requests run. Every caller receives its own data,
  ///   each result is cached for its parameter, and the stream follows only the
  ///   parameter that was requested last. Use [cancel] to save the bandwidth of the
  ///   request that nobody looks at any more.
  ///
  /// ### Use Cases:
  /// - Filter tabs, pagination, and dropdown selections where rapid user interactions
  ///   should smoothly update without requiring `try/catch(TrooperCancelledException)`
  ///   blocks in the UI layer.
  ///
  /// ```dart
  /// // The user switches the filter before the first list has arrived:
  /// final f1 = query.get((filter: 'active'));
  /// final f2 = query.get((filter: 'archived'));
  ///
  /// await f1; // the active items
  /// await f2; // the archived items, which the stream shows
  ///
  /// // Pull-to-refresh while the list is loading: one result for both callers.
  /// final f3 = query.get((filter: 'archived'));
  /// final f4 = query.refresh((filter: 'archived'));
  /// ```
  forward,

  /// Allows multiple requests to run concurrently in parallel without cancelling earlier ones.
  ///
  /// ### Behavior:
  /// - **Network**: All requests execute concurrently until completion. No `TrooperCancelToken`
  ///   is cancelled.
  /// - **Individual Callers**: Every caller awaiting `get()` receives its own specific result.
  /// - **Stream and Cache Protection**: A sequence-ID guard ensures that only chronologically
  ///   newer requests update the reactive stream and cache. If an older request completes
  ///   after a newer one (out-of-order arrival), its result is returned to its direct caller
  ///   but discarded by the stream, preventing state corruption.
  ///
  /// ### Use Cases:
  /// - Independent background jobs or export tasks (e.g. exporting PDF and CSV simultaneously).
  /// - Fire-and-forget computations where every caller must receive its specific output.
  ///
  /// ```dart
  /// // Two parallel export jobs run simultaneously:
  /// final pdfFuture = exportQuery.get((format: 'pdf'));
  /// final csvFuture = exportQuery.get((format: 'csv'));
  ///
  /// final (pdf, csv) = await (pdfFuture, csvFuture).wait;
  /// ```
  parallel,
}
