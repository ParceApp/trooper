# trooper_flutter

Flutter widgets for [Trooper](https://github.com/ParceApp/trooper/tree/main/packages/trooper).
Name the data a widget shows. Loading, errors, retries, caching and fresh data after the app
comes back are taken care of.

You need no other state management package. If you use BLoC, both work side by side, see
[With BLoC](#with-bloc).

## Quick start

Trooper is not on pub.dev yet, so depend on the repository:

```yaml
dependencies:
  trooper_flutter:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper_flutter

dependency_overrides:
  trooper:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper
```

**1. Say where data comes from.** A controller lists what your app can load:

<!-- snippet: packages/trooper_flutter/example/lib/quick_start.dart#controller -->
```dart
class QuoteController extends TrooperController {
  QuoteController(this._api);

  final QuoteApi _api;

  late final quote = query<String, ()>(
    namespace: 'quote',
    fetch: (_) => _api.randomQuote(),
  );
}
```

**2. Put the controller above your app.** `TrooperScope` creates it, pauses it while the app
is in the background, and disposes it:

<!-- snippet: packages/trooper_flutter/example/lib/quick_start.dart#main -->
```dart
void main() => runApp(
  TrooperScope(
    create: (context) => QuoteController(QuoteApi()),
    child: const MaterialApp(home: QuotePage()),
  ),
);
```

**3. Show the data.** `TrooperBuilder` loads it when the widget appears:

<!-- snippet: packages/trooper_flutter/example/lib/quick_start.dart#page -->
```dart
class QuotePage extends StatelessWidget {
  const QuotePage({super.key});

  @override
  Widget build(BuildContext context) {
    final quote = context.trooper<QuoteController>().quote;
    return Scaffold(
      body: Center(child: TrooperBuilder(quote, data: (_, text) => Text(text))),
      floatingActionButton: FloatingActionButton(
        onPressed: quote.reload,
        child: const Icon(Icons.refresh),
      ),
    );
  }
}
```

That is a complete app. It shows a spinner at first and a retry button if loading fails. A
later refresh keeps the old text on the screen until the new one is there, even if it fails.

## What a controller can offer

This is the controller of the [example app](example), with every kind of data an app needs.
The first type is what you get, the last one is the parameter you have to pass. `()` means
none. Local state never has one.

<!-- snippet: packages/trooper_flutter/example/lib/data/library_controller.dart#controller -->
```dart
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
  late final wishList = local<Set<int>>(
    namespace: 'wish-list',
    initialValue: const {},
  );

  /// Puts a book on the wish list, or takes it off.
  void toggleWish(int id) => wishList.update(
    (wishes) => wishes.contains(id) ? wishes.difference({id}) : {...wishes, id},
  );
}
```

The people who know the server write this class. The people who build screens only use it.

## What you can show

`TrooperBuilder` takes any source that needs no further parameter:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#sources -->
```dart
// A query without a parameter, a stream, local state, an endless list.
TrooperBuilder(c.wishList, data: (_, wishes) => Text('$wishes')),
// One key of a keyed query.
TrooperBuilder(c.book[id], data: (_, book) => Text(book.title)),
// A query with its parameter.
TrooperBuilder(
  c.search.withParams((term: 'oslo')),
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
```

Mistakes are compile errors: a missing parameter (`TrooperBuilder(c.search, ...)`), a wrong
one (`c.search.withParams((name: 'oslo'))`), or the wrong type in `data`.

**Key or parameter?** A key says which object you want, and every key has its own state:
`c.book[1]` and `c.book[2]`. A parameter says how you ask for it, for example the text of a
search field or a language, and a new value replaces the old one. So if two of them can be on
the screen at the same time, use `keyedQuery` and a key. In debug mode you get an error with
this advice if two widgets ask one query for different parameters.

### Without looking up the controller

A widget that shows just one thing does not need the line with `context.trooper`.
`TrooperBuilder.of` takes the controller from the scope above, as `BlocBuilder` does with a
bloc. Name its type and what you want of it:

<!-- snippet: packages/trooper_flutter/example/lib/ui/catalogue_page.dart#of -->
```dart
Widget build(BuildContext context) => TrooperBuilder.of(
  (LibraryController c) => c.wishList.select((wishes) => wishes.length),
  data: (context, count) => Badge.count(
    count: count,
    isLabelVisible: count > 0,
    child: const Icon(Icons.favorite_outline),
  ),
);
```

If you forget the type, the editor says that `c` can be `null`. To use another controller,
pass it: `controller: library`. Then `c` needs no type. For the complete state (see below)
there is `TrooperBuilder.stateOf`.

### Loading and errors, once for the whole app

<!-- snippet: packages/trooper_flutter/example/lib/main.dart#defaults -->
```dart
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
```

`onRefreshError` gets the context of the widget that shows the data, so `ScaffoldMessenger`
and `Navigator` work although `TrooperDefaults` is above `MaterialApp`.

A single place can differ with the `loading` and `error` arguments of `TrooperBuilder`. In a
`CustomScrollView` the defaults are turned into slivers for you, and your own arguments
return a sliver like `data` does.

### When the key or the parameter changes

The user opens another chapter, or types another search term. Until the new data is there,
you see the loading widget, as for the first load. To show something else, add `switching`.
It gets the data that was on the screen before:

<!-- snippet: packages/trooper_flutter/example/lib/ui/search_page.dart#switching -->
```dart
Widget _results(LibraryController library) => TrooperBuilder(
  library.search.withParams((term: _term)),
  data: (context, books) => _BookList(books),
  switching: (context, previous) =>
      Opacity(opacity: 0.5, child: _BookList(previous)),
);
```

The old data leaves the screen as soon as the new source has data or an error. Data that was
cleared, for example on logout, is not passed on.

### The complete state

If a screen shows more than the data, `TrooperBuilder.state` gives you every case, and the
compiler checks that you handle all of them:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#state -->
```dart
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
```

## Endless lists

`LoadMoreFooter` goes after the last item. It loads the next page when it becomes visible,
offers a retry when a page failed, and disappears after the last page:

<!-- snippet: packages/trooper_flutter/example/lib/ui/catalogue_page.dart#list -->
```dart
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
```

`items` joins the pages if each page is a plain `List`. For your own page class, use
`books.pages`.

`reload` belongs to every source. Unlike `refresh` it never throws, which is what a gesture
needs: a failure is shown by the widgets. An endless list starts again at its first page.

## Writing data

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#mutation -->
```dart
Widget build(BuildContext context) => TrooperMutationBuilder(
  library.addReview,
  onSuccess: (context, _) => Navigator.of(context).pop(),
  builder: (context, state, run) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (state case DataError(:final error)) Text('$error'),
      FilledButton(
        onPressed: state.isLoading
            ? null
            : () => run((bookId: 1, review: review)),
        child: const Text('Publish'),
      ),
    ],
  ),
);
```

`run` never throws, and a second tap while it runs does nothing. The state belongs to this
one widget. What loads again after a success is decided once, in the controller, with
`invalidateOnSuccess`. To reload the reviews of one book instead of all:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#one-key -->
```dart
late final addReview = mutation<void, ({int bookId, Review review})>(
  namespace: 'add-review',
  action: (p) => _api.addReview(p.bookId, p.review),
  sideEffects: TrooperMutationSideEffects(
    onSuccess: (_, p) => reviews.invalidateKey(p.bookId),
  ),
);
```

State that never leaves the device needs no mutation. Change it with `set` or `update`:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#local -->
```dart
late final session = local<String?>(namespace: 'session', initialValue: null);

void login(String name) => session.set(name);

/// Deletes all data, so the next user never sees it. The session is `null`.
void logout() => clear();
```

`clear()` deletes the data of one controller and those below it, also on disk, and local state
returns to its initial value. Call it on every controller that holds data of a user.

## Things that happen once

Navigation and snack bars belong in a `TrooperListener`. It reports what changes while it is
on the screen, not what it finds there. This one sends the user to the login page from
wherever they are:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#listener -->
```dart
final _navigator = GlobalKey<NavigatorState>();

@override
Widget build(BuildContext context) => TrooperListener(
  widget.controller.session,
  onData: (context, user) => _navigator.currentState!.pushNamedAndRemoveUntil(
    user == null ? '/login' : '/home',
    (_) => false,
  ),
  child: MaterialApp(
    navigatorKey: _navigator,
    initialRoute: '/login',
    routes: {
      '/login': (_) => const Text('Please log in'),
      '/home': (_) => const Text('Welcome'),
    },
  ),
);
```

## Providing controllers

| You want | Use |
| :--- | :--- |
| A controller for the whole app | `TrooperScope(create: ..., child: ...)` above `MaterialApp` |
| Several of them | `MultiTrooperScope(create: [...], child: ...)` |
| A controller for one page | `TrooperScope.builder(create: ..., builder: ...)` |
| To hand a page's controller to a new route | `TrooperScope.value(controller, child: ...)` |
| To find it below | `context.trooper<LibraryController>()`, or directly `TrooperBuilder.of` |

`TrooperScope.builder` needs no lookup, so nothing can be missing at runtime:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#builder -->
```dart
Widget build(BuildContext context) => TrooperScope.builder(
  create: (context) => LibraryController(api),
  builder: (context, library) => TrooperBuilder(
    library.books,
    data: (context, books) => Text('${books.items.length} books'),
  ),
);
```

Look controllers up in `build`, not in `initState`. Then you can give each user a new
controller with `TrooperScope(key: ValueKey(userId), ...)`: pages that a `navigatorKey` or
`go_router` keeps alive find the new one.

If you already provide objects with `provider`, `get_it` or `flutter_bloc`, keep doing so.
Every widget here takes a source, wherever its controller comes from.

## When data loads

| What happens | What Trooper does |
| :--- | :--- |
| A widget appears | Loads if there is no data, if it is older than `timeToLive`, or if the last attempt failed |
| It rebuilds, or more widgets show the same source | Nothing |
| `invalidate()`, for example after a mutation | Loads again what is on the screen, and keeps the old data visible |
| `clear()`, for example on logout | Hides all data at once, and loads again what is still on the screen |
| The app comes back after 10 seconds or more | Loads again what is on the screen and older than `timeToLive`. Endless lists and queries without a cache stay as they are |
| The device is online again (`TrooperScope.online`) | Loads again what failed or is outdated |
| Data gets old while you look at it | Nothing. Call `reload`, or use a stream |

`timeToLive` and the two switches for returning (`refetchOnResume`, `refetchOnReconnect`) are
part of `TrooperConfig`. They live in the controller, next to the data they are about.

### If old data must not be shown

Old data stays on the screen while it loads again, and also if that fails. For most apps this
is right. Where it is not, for example for an account balance, say so in the controller with
`TrooperConfig(stalePolicy: StalePolicy.discardStaleOnRefresh)`. Then a reload shows the
loading widget, and a failure shows the error widget. An endless list keeps its pages in any
case.

## With BLoC

`trooper_bloc` turns sources into the states of a `Tubit` or `Tloc`. Both packages show the
same data without loading it twice, so you can start with `TrooperBuilder` and add a bloc
where a screen needs real logic. `c.feed.select(...)` and `c.user.and(c.orders)` are normal
sources and work in a bloc as well.

## Testing widgets

Pass a `FakeAccessor` from `package:trooper/testing.dart` and decide what the widget sees:

```dart
final reviews = FakeAccessor<List<Review>, ()>();
await tester.pumpWidget(MaterialApp(home: ReviewSummary(reviews)));
reviews.emitError('No connection');
await tester.pump();
expect(find.text('No connection'), findsOneWidget);
```

For a whole page, provide a real controller with a fake API, as the tests of the
[example app](example) do.
