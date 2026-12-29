import 'dart:async';

/// A book in the catalogue.
typedef Book = ({int id, String title, String author});

/// What a reader thinks of a book.
typedef Review = ({String text, int stars});

/// Stands in for a real server. It is slow, and it can go offline.
class LibraryApi {
  final StreamController<bool> _online = StreamController.broadcast();
  bool _isOnline = true;

  final List<Book> _books = [
    for (var id = 1; id <= 60; id++)
      (
        id: id,
        title:
            '${_things[id % _things.length]} of ${_places[id % 7]}, vol. $id',
        author: _authors[id % _authors.length],
      ),
  ];
  final Map<int, List<Review>> _reviews = {
    1: [(text: 'Could not stop reading.', stars: 5)],
  };

  static const _things = ['The Clocks', 'A History', 'The Gardens', 'Letters'];
  static const _places = [
    'Prague',
    'the North',
    'Glass',
    'Summer',
    'Oslo',
    'Rain',
    'Salt',
  ];
  static const _authors = ['M. Okafor', 'J. Lindqvist', 'S. Moreau'];

  /// Emits whenever the connection changes.
  Stream<bool> get online => _online.stream;

  bool get isOnline => _isOnline;

  set isOnline(bool value) {
    _isOnline = value;
    _online.add(value);
  }

  Future<List<Book>> books({required int page}) =>
      _respond(() => _books.skip((page - 1) * 20).take(20).toList());

  Future<Book> book(int id) =>
      _respond(() => _books.firstWhere((book) => book.id == id));

  Future<List<Book>> search(String term) => _respond(
    () => [
      for (final book in _books)
        if (book.title.toLowerCase().contains(term.toLowerCase())) book,
    ],
  );

  Future<List<Review>> reviews(int bookId) =>
      _respond(() => List.of(_reviews[bookId] ?? const []));

  Future<void> addReview(int bookId, Review review) =>
      _respond(() => _reviews.putIfAbsent(bookId, () => []).insert(0, review));

  Future<T> _respond<T>(T Function() answer) async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!_isOnline) throw const OfflineException();
    return answer();
  }
}

/// The server cannot be reached.
class OfflineException implements Exception {
  const OfflineException();

  @override
  String toString() => 'No connection';
}
