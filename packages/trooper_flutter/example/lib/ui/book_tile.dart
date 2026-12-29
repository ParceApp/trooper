import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/ui/book_page.dart';

/// One book in a list. A tap on the heart rebuilds only this heart.
class BookTile extends StatelessWidget {
  const BookTile(this.book, {super.key});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final library = context.trooper<LibraryController>();
    return ListTile(
      title: Text(book.title),
      subtitle: Text(book.author),
      trailing: TrooperBuilder(
        library.wishList.select((wishes) => wishes.contains(book.id)),
        data: (context, isWished) => IconButton(
          tooltip: 'Wish list',
          isSelected: isWished,
          icon: const Icon(Icons.favorite_outline),
          selectedIcon: const Icon(Icons.favorite),
          onPressed: () => library.toggleWish(book.id),
        ),
      ),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => BookPage(id: book.id))),
    );
  }
}
