import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/ui/book_tile.dart';

/// A query with a parameter: the search term.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _term = '';

  @override
  Widget build(BuildContext context) {
    final library = context.trooper<LibraryController>();
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Search a title'),
          onSubmitted: (term) => setState(() => _term = term.trim()),
        ),
      ),
      body: _term.isEmpty
          ? const Center(child: Text('Type a word and press enter.'))
          : _results(library),
    );
  }

  // #region switching
  Widget _results(LibraryController library) => TrooperBuilder(
    library.search.withParams((term: _term)),
    data: (context, books) => _BookList(books),
    switching: (context, previous) =>
        Opacity(opacity: 0.5, child: _BookList(previous)),
  );
  // #endregion
}

class _BookList extends StatelessWidget {
  const _BookList(this.books);

  final List<Book> books;

  @override
  Widget build(BuildContext context) => books.isEmpty
      ? const Center(child: Text('Nothing found.'))
      : ListView(children: [for (final book in books) BookTile(book)]);
}
