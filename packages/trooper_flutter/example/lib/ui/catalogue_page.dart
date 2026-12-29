import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/ui/book_tile.dart';
import 'package:trooper_flutter_example/ui/search_page.dart';

/// An endless list with pull to refresh.
class CataloguePage extends StatelessWidget {
  const CataloguePage({required this.api, super.key});

  /// Only for the switch that plays "no connection".
  final LibraryApi api;

  @override
  Widget build(BuildContext context) {
    final library = context.trooper<LibraryController>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Library'),
        actions: [
          _OnlineSwitch(api),
          const _WishCount(),
          IconButton(
            tooltip: 'Search',
            icon: const Icon(Icons.search),
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
          ),
        ],
      ),
      // #region list
      body: TrooperBuilder(
        library.books,
        data: (context, books) {
          final items = books.items;
          return RefreshIndicator(
            onRefresh: library.books.reload,
            child: ListView.builder(
              itemCount: items.length + 1,
              itemBuilder: (context, index) => index < items.length
                  ? BookTile(items[index])
                  : LoadMoreFooter(library.books),
            ),
          );
        },
      ),
      // #endregion
    );
  }
}

class _WishCount extends StatelessWidget {
  const _WishCount();

  @override
  // #region of
  Widget build(BuildContext context) => TrooperBuilder.of(
    (LibraryController c) => c.wishList.select((wishes) => wishes.length),
    data: (context, count) => Badge.count(
      count: count,
      isLabelVisible: count > 0,
      child: const Icon(Icons.favorite_outline),
    ),
  );
  // #endregion
}

class _OnlineSwitch extends StatefulWidget {
  const _OnlineSwitch(this.api);

  final LibraryApi api;

  @override
  State<_OnlineSwitch> createState() => _OnlineSwitchState();
}

class _OnlineSwitchState extends State<_OnlineSwitch> {
  @override
  Widget build(BuildContext context) {
    final isOnline = widget.api.isOnline;
    return IconButton(
      tooltip: isOnline ? 'Go offline' : 'Go online',
      icon: Icon(isOnline ? Icons.wifi : Icons.wifi_off),
      onPressed: () => setState(() => widget.api.isOnline = !isOnline),
    );
  }
}
