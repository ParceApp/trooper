import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';

/// The snippets of the README that are not part of the app.
// ignore_for_file: public_member_api_docs

Widget titles(LibraryController c, int id) => Column(
  children: [
    // #region sources
    // A query without a parameter, a stream, local state, an endless list.
    TrooperBuilder(c.wishList, data: (_, wishes) => Text('$wishes')),
    // One key of a keyed query.
    TrooperBuilder(c.book[id], data: (_, book) => Text(book.title)),
    // A query with its parameter.
    TrooperBuilder(
      c.search.at((term: 'oslo')),
      data: (_, books) => Text('${books.length} books'),
    ),
    // A part of the data. Rebuilds only when that part changes.
    TrooperBuilder(
      c.wishList.select((wishes) => wishes.length),
      data: (_, count) => Text('$count'),
    ),
    // Two sources at once.
    TrooperBuilder(
      c.book[id].and(c.reviews[id]),
      data: (_, both) {
        final (book, reviews) = both;
        return Text('${book.title}: ${reviews.length} reviews');
      },
    ),
    // #endregion
  ],
);

class ReviewSummary extends StatelessWidget {
  const ReviewSummary(this.reviews, {super.key});

  final Accessor<List<Review>, ()> reviews;

  @override
  // #region state
  Widget build(BuildContext context) => TrooperBuilder.state(
    reviews,
    builder: (context, state) => switch (state) {
      DataLoaded(:final data) || DataError(staleData: final data?) => Text(
        '${data.length} reviews${state.isError ? ' (offline)' : ''}',
      ),
      DataError(:final error) => Text('$error'),
      DataLoading() || DataInitial() => const Text('…'),
    },
  );
  // #endregion
}

/// A page with its own controller.
class ArchivePage extends StatelessWidget {
  const ArchivePage(this.api, {super.key});

  final LibraryApi api;

  @override
  // #region builder
  Widget build(BuildContext context) => TrooperScope.builder(
    create: (context) => LibraryController(api),
    builder: (context, library) => TrooperBuilder(
      library.books,
      data: (context, books) => Text('${books.items.length} books'),
    ),
  );
  // #endregion
}

class WishWatcher extends StatelessWidget {
  const WishWatcher(this.library, {required this.child, super.key});

  final LibraryController library;
  final Widget child;

  @override
  // #region listener
  Widget build(BuildContext context) => TrooperListener(
    library.wishList,
    onData: (context, wishes) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${wishes.length} books on your wish list')),
    ),
    child: child,
  );
  // #endregion
}

class PublishButton extends StatelessWidget {
  const PublishButton(this.library, {required this.review, super.key});

  final LibraryController library;
  final Review review;

  @override
  // #region mutation
  Widget build(BuildContext context) => TrooperMutationBuilder(
    library.addReview,
    onSuccess: (context, _) => Navigator.of(context).pop(),
    builder: (context, state, run) => FilledButton(
      onPressed: state.isLoading
          ? null
          : () => run((bookId: 1, review: review)),
      child: Text(state.isError ? 'Try again' : 'Publish'),
    ),
  );
  // #endregion
}
