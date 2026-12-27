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
```

Mistakes are compile errors: a missing parameter (`TrooperBuilder(c.search, ...)`), a wrong
one (`c.search.at((name: 'oslo'))`), or the wrong type in `data`.

A plain `query` has one state. To show two parameters at the same time, for example two open
book pages, use `keyedQuery` and `c.book[id]`. In debug mode you get an error with this
advice if two widgets ask one query for different parameters.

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

A single place can differ with the `loading` and `error` arguments of `TrooperBuilder`. The
defaults also work inside a `CustomScrollView`.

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

`reload` belongs to every source. Unlike `refresh` it never throws, which is what a gesture
needs: a failure is shown by the widgets.

## Writing data

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#mutation -->
```dart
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
```

`run` never throws, and a second tap while it runs does nothing. The state belongs to this
one widget. What loads again after a success is decided once, in the controller, with
`invalidateOnSuccess`.

## Things that happen once

Navigation and snack bars belong in a `TrooperListener`. It reports what changes while it is
on the screen, not what it finds there:

<!-- snippet: packages/trooper_flutter/example/lib/readme_snippets.dart#listener -->
```dart
Widget build(BuildContext context) => TrooperListener(
  library.wishList,
  onData: (context, wishes) => ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('${wishes.length} books on your wish list')),
  ),
  child: child,
);
```

## Providing controllers

| You want | Use |
| :--- | :--- |
| A controller for the whole app | `TrooperScope(create: ..., child: ...)` above `MaterialApp` |
| Several of them | `MultiTrooperScope(create: [...], child: ...)` |
| A controller for one page | `TrooperScope.builder(create: ..., builder: ...)` |
| To hand a page's controller to a new route | `TrooperScope.value(controller, child: ...)` |
| To find it below | `context.trooper<LibraryController>()` |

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

If you already provide objects with `provider`, `get_it` or `flutter_bloc`, keep doing so.
Every widget here takes a source, wherever its controller comes from.

## When data loads

| What happens | What Trooper does |
| :--- | :--- |
| A widget appears | Loads if there is no data, if it is older than `timeToLive`, or if the last attempt failed |
| It rebuilds, or more widgets show the same source | Nothing |
| `invalidate()`, for example after a mutation | Loads again what is on the screen, and keeps the old data visible |
| The app comes back after 10 seconds or more | Loads again what is on the screen and outdated |
| The device is online again (`TrooperScope.online`) | Loads again what failed or is outdated |
| Data gets old while you look at it | Nothing. Call `reload`, or use a stream |

`timeToLive` and the two switches for returning (`refetchOnResume`, `refetchOnReconnect`) are
part of `TrooperConfig`. They live in the controller, next to the data they are about.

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
