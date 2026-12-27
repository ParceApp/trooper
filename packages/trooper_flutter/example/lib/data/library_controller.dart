import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';

/// Everything the user interface can ask for.
///
/// This is the agreement between the people who know the server and the people
/// who build screens. No screen knows [LibraryApi].
// #region controller
class LibraryController extends TrooperController {
  LibraryController(this._api);

  final LibraryApi _api;

  /// One page of the catalogue. Only [books] uses it.
  late final _booksPage = query<List<Book>, ({() filter, int page})>(
    namespace: 'books',
    fetch: (p) => _api.books(page: p.page),
    config: const TrooperConfig.noCache(),
  );

  /// The catalogue as an endless list.
  late final books = loadMore(
    source: _booksPage,
    initialPageParam: 1,
    // The parameter of the next page, or null after the last one.
    nextPageParam: (last, all) => last.length < 20 ? null : all.length + 1,
  );

  /// One book: `books[id]`.
  late final book = keyedQuery<int, Book, ()>(
    namespace: 'book',
    fetch: (id, _) => _api.book(id),
  );

  /// The books that match a search term.
  late final search = query<List<Book>, ({String term})>(
    namespace: 'search',
    fetch: (p) => _api.search(p.term),
  );

  /// The reviews of a book: `reviews[bookId]`.
  late final reviews = keyedQuery<int, List<Review>, ()>(
    namespace: 'reviews',
    fetch: (bookId, _) => _api.reviews(bookId),
  );

  /// Adds a review. The list of reviews loads again by itself.
  late final addReview = mutation<void, ({int bookId, Review review})>(
    namespace: 'add-review',
    action: (p) => _api.addReview(p.bookId, p.review),
    invalidateOnSuccess: [reviews],
  );

  /// The books on the wish list of this device.
  late final wishList = local<Set<int>, ()>(
    namespace: 'wish-list',
    initialValue: const {},
  );

  /// Puts a book on the wish list, or takes it off.
  void toggleWish(int id) => wishList.update(
    (wishes) => wishes.contains(id) ? wishes.difference({id}) : {...wishes, id},
    (),
  );
}

// #endregion
