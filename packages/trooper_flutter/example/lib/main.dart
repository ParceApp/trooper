import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_api.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';
import 'package:trooper_flutter_example/ui/catalogue_page.dart';

void main() => runApp(LibraryApp(api: LibraryApi()));

/// Creates the controller and says once how loading and errors look.
class LibraryApp extends StatelessWidget {
  const LibraryApp({required this.api, super.key});

  final LibraryApi api;

  @override
  Widget build(BuildContext context) => TrooperScope(
    create: (_) => LibraryController(api),
    online: api.online,
    // #region defaults
    child: TrooperDefaults(
      loading: (_) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      ),
      error: (_, error, retry) => _ErrorView(error, retry: retry),
      onRefreshError: (context, error, retry) =>
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not refresh: $error'),
              action: SnackBarAction(label: 'Retry', onPressed: retry),
            ),
          ),
      child: MaterialApp(
        title: 'Library',
        theme: ThemeData(colorSchemeSeed: Colors.teal),
        home: CataloguePage(api: api),
      ),
    ),
    // #endregion
  );
}

class _ErrorView extends StatelessWidget {
  const _ErrorView(this.error, {required this.retry});

  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Text('$error'),
          FilledButton.tonal(onPressed: retry, child: const Text('Try again')),
        ],
      ),
    ),
  );
}
