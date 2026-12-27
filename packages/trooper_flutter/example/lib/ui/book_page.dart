import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/ui/review_form.dart';

/// Two sources on one page. Each loads, fails and retries on its own.
class BookPage extends StatelessWidget {
  const BookPage({required this.id, super.key});

  final int id;

  @override
  Widget build(BuildContext context) {
    final library = context.trooper<LibraryController>();
    return Scaffold(
      appBar: AppBar(title: const Text('Book')),
      floatingActionButton: FloatingActionButton.extended(
        label: const Text('Write a review'),
        icon: const Icon(Icons.rate_review_outlined),
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => ReviewForm(bookId: id),
        ),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: TrooperBuilder(
              library.book[id],
              data: (context, book) => ListTile(
                title: Text(
                  book.title,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                subtitle: Text(book.author),
              ),
            ),
          ),
          TrooperBuilder(
            library.reviews[id],
            data: (context, reviews) => SliverList.list(
              children: [
                if (reviews.isEmpty)
                  const ListTile(title: Text('No reviews yet.')),
                for (final (:text, :stars) in reviews)
                  ListTile(title: Text(text), subtitle: Text('★' * stars)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
