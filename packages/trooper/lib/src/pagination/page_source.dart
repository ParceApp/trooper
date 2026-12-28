import 'package:trooper/src/core/accessor.dart';
import 'package:trooper/src/pagination/load_more.dart';
import 'package:trooper/src/storage/cache_entry.dart';
import 'package:trooper/types/parameter.dart';

/// What a [LoadMore] feed needs from its page query besides [Accessor].
///
/// Implemented by queries and their facades. A feed over any other accessor
/// always asks it for the first page and keeps loaded pages visible.
abstract interface class PageSource<TPage, P extends Parameter> {
  /// Whether old data stays visible while it loads again and next to an error.
  bool get keepsStaleData;

  /// Reads the known page of [parameter] without fetching it, or returns `null`
  /// at once if pages are not persisted.
  ///
  /// Completes with `null` if there is none, if it cannot be read, or if it
  /// expired and the query discards stale data.
  Future<CacheEntry<TPage>?>? readKnown(P parameter);
}
