import 'dart:async';
import 'package:meta/meta.dart';
import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/lifecycle/lifecycle_aware.dart';
import 'package:trooper/src/pagination/page_source.dart';
import 'package:trooper/src/state/stateful_data.dart';
import 'package:trooper/src/state/visible_data.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/src/storage/clearable.dart';
import 'package:trooper/src/stream/stateful_stream.dart';
import 'package:trooper/src/stream/stateful_stream_controller.dart';
import 'package:trooper/types/parameter.dart';

/// Accumulated pages of a [LoadMore] feed, including the status of the next-page request.
///
/// The load-more status lives inside the data so the feed stays [DataLoaded] while
/// the next page is loading or has failed. The list remains visible and only the
/// footer (spinner or retry button) needs to react to [isFetchingNextPage] and [nextPageError].
///
/// If a page is a plain `List`, [LoadMoreItems.items] returns all loaded items.
/// For other page types, read them from [pages].
@immutable
final class LoadMoreData<TPage, PP extends Object> {
  /// Creates a [LoadMoreData] snapshot.
  LoadMoreData({
    required List<TPage> pages,
    required List<PP> pageParams,
    this.nextPageParam,
    this.isFetchingNextPage = false,
    this.nextPageError,
    this.nextPageStackTrace,
  }) : pages = List.unmodifiable(pages),
       pageParams = List.unmodifiable(pageParams);

  /// All loaded pages in load order.
  final List<TPage> pages;

  /// The page parameter used to load each entry of [pages].
  final List<PP> pageParams;

  /// The parameter of the next page, or `null` if the last page was reached.
  final PP? nextPageParam;

  /// Whether a next-page request is currently in flight.
  final bool isFetchingNextPage;

  /// The error of the last failed next-page request, or `null`.
  final Object? nextPageError;

  /// The stack trace of [nextPageError], if available.
  final StackTrace? nextPageStackTrace;

  /// Whether another page can be loaded.
  bool get hasNextPage => nextPageParam != null;

  /// Whether the last next-page request failed.
  bool get hasNextPageError => nextPageError != null;

  /// Returns a copy with the given fields replaced.
  ///
  /// Set [clearNextPageError] to remove [nextPageError] and [nextPageStackTrace].
  LoadMoreData<TPage, PP> copyWith({
    bool? isFetchingNextPage,
    Object? nextPageError,
    StackTrace? nextPageStackTrace,
    bool clearNextPageError = false,
  }) => LoadMoreData<TPage, PP>(
    pages: pages,
    pageParams: pageParams,
    nextPageParam: nextPageParam,
    isFetchingNextPage: isFetchingNextPage ?? this.isFetchingNextPage,
    nextPageError: clearNextPageError
        ? null
        : (nextPageError ?? this.nextPageError),
    nextPageStackTrace: clearNextPageError
        ? null
        : (nextPageStackTrace ?? this.nextPageStackTrace),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LoadMoreData<TPage, PP> &&
          _listEquals(other.pages, pages) &&
          _listEquals(other.pageParams, pageParams) &&
          other.nextPageParam == nextPageParam &&
          other.isFetchingNextPage == isFetchingNextPage &&
          other.nextPageError == nextPageError;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(pages),
    Object.hashAll(pageParams),
    nextPageParam,
    isFetchingNextPage,
    nextPageError,
  );

  @override
  String toString() =>
      'LoadMoreData<$TPage, $PP>(pages: ${pages.length}, '
      'nextPageParam: $nextPageParam, isFetchingNextPage: $isFetchingNextPage, '
      'nextPageError: $nextPageError)';
}

bool _listEquals<E>(List<E> a, List<E> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Convenience accessors for feeds whose pages are plain lists.
extension LoadMoreItems<E, PP extends Object> on LoadMoreData<List<E>, PP> {
  /// All items of all loaded pages, flattened in load order.
  List<E> get items => [for (final page in pages) ...page];
}

/// Load-more (infinite scroll) decorator over an existing page query.
///
/// Wraps any [Accessor] whose parameter has the shape `({F filter, PP page})` and
/// accumulates its pages into a single [LoadMoreData]. Every page is fetched through
/// the wrapped source via [Accessor.refresh], so retry, timeout, deduplication,
/// cancellation, telemetry, and side effects of the source apply to each page.
///
/// If the source is a query with `persist:` and a `timeToLive`, the feed starts
/// with the stored first page, also without a network: without a request while
/// the page is fresh, and as [DataRefreshing] while an expired page loads again.
/// With `StalePolicy.discardStaleOnRefresh`, expired pages are not shown, and
/// loaded pages are hidden during a reload.
///
/// - [F] is the feed filter (use `()` for an unfiltered feed).
/// - [PP] is the page parameter, for example an `int` page number or a cursor.
///
/// Consumers watch the [LoadMore] feed, not the wrapped source: the source only
/// holds the most recently requested page.
///
/// ### Example:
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
///
/// controller.articleFeed.watch(initialParameter: (category: 'tech'), eager: true);
/// controller.articleFeed.fetchNextPage(); // e.g. when scrolled near the end
/// ```
///
/// When the wrapped source is invalidated (for example by a mutation's
/// `invalidateOnSuccess`), the feed reloads its first page if it has listeners,
/// or resets to [DataInitial] otherwise.
final class LoadMore<TPage, F extends Parameter, PP extends Object>
    with LifecycleAware
    implements Accessor<LoadMoreData<TPage, PP>, F>, Clearable {
  /// Creates a [LoadMore] feed over [source].
  ///
  /// [nextPageParam] receives the last loaded page and all loaded pages and returns
  /// the parameter of the next page, or `null` if there are no more pages.
  LoadMore({
    required this.source,
    required this.initialPageParam,
    required this.nextPageParam,
  }) {
    final stream = source.stream;
    _sourceHadState = !stream.isInitial;
    // Following the source must not count as watching it: an invalidated source
    // would otherwise reload its last page in addition to this feed.
    final stopObserving = stream.observe(_SourceObserver(this));
    if (stopObserving != null) {
      _stopFollowingSource = () async => stopObserving();
    } else {
      _stopFollowingSource = stream
          .listen(_onSourceState, onError: (Object _) {})
          .cancel;
    }
  }

  /// The wrapped page query.
  final Accessor<TPage, ({F filter, PP page})> source;

  /// The page parameter of the first page.
  final PP initialPageParam;

  /// Resolves the next page parameter, returning `null` when the end is reached.
  final PP? Function(TPage lastPage, List<TPage> allPages) nextPageParam;

  final StatefulStreamController<LoadMoreData<TPage, PP>> _controller =
      StatefulStreamController<LoadMoreData<TPage, PP>>();
  late final Future<void> Function() _stopFollowingSource;

  F? _filter;
  int _generation = 0;
  Future<LoadMoreData<TPage, PP>>? _firstPageFuture;
  Future<void>? _nextPageFuture;
  Completer<void>? _nextPageDone;
  bool _sourceHadState = false;

  /// Whether pages may come from a request that the source is running already.
  bool _joinsSource = false;

  /// Whether the visible pages are invalidated and will load again.
  bool _needsReload = false;

  /// Whether stored pages may be older than an [invalidate].
  bool _distrustsStorage = false;
  bool _isDisposed = false;

  /// What the source knows besides loading, if it is a query.
  late final PageSource<TPage, ({F filter, PP page})>? _pages =
      switch (source) {
        final PageSource<TPage, ({F filter, PP page})> pages => pages,
        _ => null,
      };

  /// The pages that stay visible during a reload.
  LoadMoreData<TPage, PP>? get _keptPages => _pages?.keepsStaleData ?? true
      ? _controller.currentState.visibleData
      : null;

  /// Whether this feed has been disposed.
  bool get isDisposed => _isDisposed;

  StateError _disposedError(String operation) =>
      StateError('Cannot call $operation() on a disposed LoadMore.');

  void _ensureNotDisposed(String operation) {
    if (_isDisposed) throw _disposedError(operation);
  }

  /// Whether another page can be loaded.
  bool get hasNextPage => _controller.currentData?.hasNextPage ?? false;

  @override
  StatefulStream<LoadMoreData<TPage, PP>> get stream => _controller.stream;

  @override
  StatefulStream<LoadMoreData<TPage, PP>> watch({
    F? initialParameter,
    bool eager = false,
  }) {
    _ensureNotDisposed('watch');
    if (eager && initialParameter != null) {
      final needsRetry = _controller.isError && !_controller.hasListeners;
      if (current() is DataInitial ||
          needsRetry ||
          _filter != initialParameter) {
        get(initialParameter).ignore();
      }
    }
    return _controller.stream;
  }

  /// Returns the loaded pages for [parameter].
  ///
  /// Returns the current pages if they were loaded for the same filter. A different
  /// filter or [forceRefresh] reloads the feed starting at the first page.
  @override
  Future<LoadMoreData<TPage, PP>> get(
    F parameter, {
    bool forceRefresh = false,
  }) {
    if (_isDisposed) return Future.error(_disposedError('get'));
    if (!forceRefresh && _filter == parameter) {
      final pending = _firstPageFuture;
      if (pending != null) return pending;
      final data = _controller.currentData;
      if (data != null && !_needsReload) return Future.value(data);
    }
    return _loadFirstPage(parameter, readsStorage: !forceRefresh);
  }

  /// Reloads the feed starting at the first page, keeping the current pages visible
  /// as [DataRefreshing] until the first page arrives, unless the source discards
  /// stale data.
  @override
  Future<LoadMoreData<TPage, PP>> refresh(F parameter) =>
      get(parameter, forceRefresh: true);

  @override
  void trigger(F parameter, {bool forceRefresh = false}) {
    _ensureNotDisposed('trigger');
    get(parameter, forceRefresh: forceRefresh).ignore();
  }

  /// Loads the next page and appends it.
  ///
  /// Does nothing if no pages are loaded, the end was reached, the first page is
  /// reloading, or the last next-page request failed (use [retryNextPage]).
  /// Concurrent calls share the in-flight request. Failures are reported
  /// through [LoadMoreData.nextPageError]; the only error thrown is a
  /// [StateError] after [dispose]. Completes early, without
  /// appending, when the feed is reset (filter change, refresh or invalidate).
  Future<void> fetchNextPage() {
    if (_isDisposed) return Future.error(_disposedError('fetchNextPage'));
    final pending = _nextPageFuture;
    if (pending != null) return pending;

    final state = _controller.currentState;
    if (state is! DataLoaded<LoadMoreData<TPage, PP>> ||
        state is DataRefreshing<LoadMoreData<TPage, PP>>) {
      return Future.value();
    }
    final data = state.data;
    final pageParam = data.nextPageParam;
    final filter = _filter;
    if (pageParam == null || filter == null || data.hasNextPageError) {
      return Future.value();
    }

    final generation = _generation;
    _controller.emitData(
      data.copyWith(isFetchingNextPage: true, clearNextPageError: true),
    );
    // Completes when the page is applied or dropped, or when the feed resets,
    // whichever comes first, independent of the source's conflict policy.
    final done = _nextPageDone = Completer<void>();
    _fetchNextPage(filter, pageParam, generation).whenComplete(() {
      if (!done.isCompleted) done.complete();
    });
    return _nextPageFuture = done.future;
  }

  /// Clears a failed next-page request and loads the next page again.
  Future<void> retryNextPage() {
    if (_isDisposed) return Future.error(_disposedError('retryNextPage'));
    final data = _controller.currentData;
    if (data != null && data.hasNextPageError && _nextPageFuture == null) {
      _controller.emitData(data.copyWith(clearNextPageError: true));
    }
    return fetchNextPage();
  }

  @override
  StatefulData<LoadMoreData<TPage, PP>> current() => _controller.currentState;

  @override
  LoadMoreData<TPage, PP>? currentData() => _controller.currentData;

  /// Drops in-flight results and loads the first page again.
  ///
  /// While someone listens to [stream], the pages stay visible as
  /// [DataRefreshing] until it arrives. Otherwise the feed resets to
  /// [DataInitial]. The wrapped source is not invalidated.
  @override
  void invalidate() {
    if (_isDisposed) return;
    _distrustsStorage = true;
    final filter = _filter;
    if (filter == null || !_controller.hasListeners) return clear();

    _resetRequests();
    _showReloading(_keptPages);
    if (_needsReload) return;
    _needsReload = true;
    // Once for all invalidations of the same moment, e.g. of feed and source.
    scheduleMicrotask(() {
      final filter = _filter;
      if (_needsReload && filter != null) _loadFirstPage(filter).ignore();
    });
  }

  /// Drops all pages and in-flight results without loading again.
  ///
  /// The wrapped source keeps its data.
  @override
  void clear() {
    if (_isDisposed) return;
    _resetRequests();
    _needsReload = false;
    _filter = null;
    _controller.emitInitial();
  }

  /// Retries the first page if it failed, or the next page if that failed.
  @override
  FutureOr<void> recover() {
    if (_isDisposed) return null;
    final filter = _filter;
    if (filter == null) return null;
    // The source may recover as well; joining its request avoids a second one.
    _joinsSource = true;
    if (_controller.isError) {
      refresh(filter).ignore();
    } else if (_controller.currentData?.hasNextPageError ?? false) {
      retryNextPage().ignore();
    }
    _joinsSource = false;
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _needsReload = false;
    _resetRequests();
    await _stopFollowingSource();
    await _controller.dispose();
  }

  Future<LoadMoreData<TPage, PP>> _loadFirstPage(
    F filter, {
    bool readsStorage = false,
  }) {
    final filterChanged = _filter != filter;
    _resetRequests();
    _needsReload = false;
    final generation = _generation;
    _filter = filter;

    final previous = filterChanged ? null : _keptPages;
    _showReloading(previous);

    final stored = readsStorage && previous == null && !_distrustsStorage
        ? _pages?.readKnown((filter: filter, page: initialPageParam))
        : null;
    return _firstPageFuture = stored == null
        ? _fetchFirstPage(filter, generation, previous)
        : _showStored(stored, filter, generation);
  }

  /// Shows the stored first page, and loads it if it is missing or expired.
  Future<LoadMoreData<TPage, PP>> _showStored(
    Future<CacheEntry<TPage>?> stored,
    F filter,
    int generation,
  ) async {
    CacheEntry<TPage>? entry;
    LoadMoreData<TPage, PP>? data;
    try {
      entry = await stored;
      if (entry != null) data = _startWith(entry.data);
    } catch (_) {
      // A stored page that cannot be used counts as missing.
    }
    if (generation != _generation) {
      final newer = _filter == filter ? _firstPageFuture : null;
      if (newer != null) return newer;
      throw TrooperCancelledException(
        message: 'The feed was reset before its stored first page was read.',
      );
    }
    if (entry == null || data == null) {
      return _fetchFirstPage(filter, generation, null);
    }

    // The source may still be untouched, but now its data is visible here.
    _sourceHadState = true;
    if (entry.isFresh) {
      _firstPageFuture = null;
      _controller.emitData(data, metadata: entry.metadata);
    } else {
      _controller.emitRefreshing(data, metadata: entry.metadata);
      _firstPageFuture = _fetchFirstPage(filter, generation, data)..ignore();
    }
    return data;
  }

  LoadMoreData<TPage, PP> _startWith(TPage page) {
    final pages = [page];
    return LoadMoreData<TPage, PP>(
      pages: pages,
      pageParams: [initialPageParam],
      nextPageParam: nextPageParam(page, pages),
    );
  }

  void _showReloading(LoadMoreData<TPage, PP>? previous) {
    if (previous != null) {
      _controller.emitRefreshing(
        previous.copyWith(isFetchingNextPage: false, clearNextPageError: true),
      );
    } else {
      _controller.emitLoading();
    }
  }

  Future<LoadMoreData<TPage, PP>> _fetchFirstPage(
    F filter,
    int generation,
    LoadMoreData<TPage, PP>? previous,
  ) async {
    try {
      final data = _startWith(await _loadPage(filter, initialPageParam));
      if (generation == _generation) {
        _distrustsStorage = false;
        _controller.emitData(data);
      }
      return data;
    } catch (error, stackTrace) {
      if (generation == _generation) {
        _controller.emitError(
          error,
          stackTrace: stackTrace,
          staleData: previous,
        );
      }
      rethrow;
    } finally {
      if (generation == _generation) {
        _firstPageFuture = null;
      }
    }
  }

  Future<TPage> _loadPage(F filter, PP page) {
    final parameter = (filter: filter, page: page);
    return _joinsSource ? source.get(parameter) : source.refresh(parameter);
  }

  Future<void> _fetchNextPage(F filter, PP pageParam, int generation) async {
    try {
      final page = await _loadPage(filter, pageParam);
      final latest = _controller.currentData;
      if (generation != _generation || latest == null) return;

      final pages = [...latest.pages, page];
      _controller.emitData(
        LoadMoreData<TPage, PP>(
          pages: pages,
          pageParams: [...latest.pageParams, pageParam],
          nextPageParam: nextPageParam(page, pages),
        ),
      );
    } catch (error, stackTrace) {
      final latest = _controller.currentData;
      if (generation != _generation || latest == null) return;

      _controller.emitData(
        latest.copyWith(
          isFetchingNextPage: false,
          nextPageError: error,
          nextPageStackTrace: stackTrace,
        ),
      );
    } finally {
      if (generation == _generation) {
        _nextPageFuture = null;
      }
    }
  }

  /// Invalidates all in-flight requests so their results are dropped.
  void _resetRequests() {
    _generation++;
    _firstPageFuture = null;
    _nextPageFuture = null;
    final done = _nextPageDone;
    _nextPageDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  /// Reacts to the wrapped source being invalidated (a transition to [DataInitial]).
  void _onSourceState(StatefulData<TPage> state) {
    if (state is! DataInitial<TPage>) {
      _sourceHadState = true;
      return;
    }
    if (!_sourceHadState || _isDisposed) return;
    _sourceHadState = false;
    invalidate();
  }
}

/// Makes a [LoadMore] follow what happens to its source.
final class _SourceObserver<TPage, F extends Parameter, PP extends Object>
    implements StateObserver<TPage> {
  const _SourceObserver(this._feed);

  final LoadMore<TPage, F, PP> _feed;

  @override
  void onState(StatefulData<TPage> state) => _feed._onSourceState(state);

  @override
  void onCleared() => _feed.clear();
}
