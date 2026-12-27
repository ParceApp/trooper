import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';

/// Everything the user interface can ask for.
///
/// This is the agreement between the people who know the server and the people
/// who build screens. No screen knows [LibraryApi].
class LibraryController extends TrooperController {
  LibraryController(this._api);

  final LibraryApi _api;

  /// The catalogue, page by page.
  late final books = loadMore(
    source: _booksPage,
    initialPageParam: 1,
    nextPageParam: (List<Book> last, List<List<Book>> all) =>
        last.length < 20 ? null : all.length + 1,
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
  void toggleWish(int bookId) {
    final wishes = {...?wishList.currentData()};
    if (!wishes.remove(bookId)) wishes.add(bookId);
    wishList.set(wishes, ());
  }

  late final _booksPage = query<List<Book>, ({() filter, int page})>(
    namespace: 'books',
    fetch: (p) => _api.books(page: p.page),
    config: const TrooperConfig.noCache(),
  );
}
