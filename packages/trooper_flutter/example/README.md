# Library: the trooper_flutter example

A small app with an endless list, search, a wish list, book pages and reviews. Run it with:

```bash
flutter run -d chrome
```

- `lib/data` is the work of the people who know the server: `LibraryController` is all that
  the screens get to see.
- `lib/ui` is the work of the people who build screens. No screen handles loading, errors,
  caching or retries. `lib/main.dart` says once how these look.

Tap the Wi-Fi icon to take the server offline, then pull to refresh, open a book or save a
review. Tap it again, and everything that failed loads by itself.
