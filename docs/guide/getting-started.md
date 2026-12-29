# Getting started

This guide assumes you can write a Dart class and have seen `async` and `await`. You do not
need to know any state management library. It uses plain Dart, so you can run it in a
terminal before you touch Flutter.

## The problem

An app asks a server for data. Asking takes time, can fail, and several screens often want
the same answer. Without help you end up with `isLoading` flags, error fields and your own
cache in every screen. Trooper keeps all of that in one place.

## 1. Add the package

Trooper is not on pub.dev yet, so depend on the repository:

```yaml
dependencies:
  trooper:
    git:
      url: https://github.com/ParceApp/trooper.git
      path: packages/trooper
```

You need Dart 3.12 or newer. In a Flutter app you need Flutter 3.47 or newer.

## 2. Something that fetches data

This class stands in for your server:

<!-- snippet: packages/trooper/example/guide/getting_started.dart#api -->
```dart
/// Stands in for your server. It waits a moment, like a real network call.
class WeatherApi {
  int calls = 0;

  Future<String> forecast(String city) async {
    calls++;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return 'Sunny in $city';
  }
}
```

## 3. A controller

A **controller** is the one place that knows which data a feature has. A **query** is data
you read from somewhere else and want to keep for a while.

<!-- snippet: packages/trooper/example/guide/getting_started.dart#controller -->
```dart
class WeatherController extends TrooperController {
  WeatherController(this.api);

  final WeatherApi api;

  late final forecast = keyedQuery<String, String, ()>(
    namespace: 'forecast',
    fetch: (city, _) => api.forecast(city),
  );
}
```

A forecast belongs to a city, and Hamburg's forecast is a different thing from Berlin's. So
this is a `keyedQuery`: every **key** has its own data, loading state and cache entry. You
pick one with square brackets, `forecast['Hamburg']`.

Read the query line from the inside out:

- `fetch` is how to get the data for one key.
- The first `String` is the key, here the city.
- The second `String` is what you get back.
- `()` is the **parameter**: it says how to ask, not which thing you mean. A language or a
  filter would be a parameter. There is none here, so you write `()` as the type and pass
  `()` when you call: `get(())`.
- `namespace` is a unique name for this data, used by the cache.
- `late final` creates the query the first time you use it.

If there is only one of something, for example the profile of the signed-in user, use
`query` instead. It works the same way without the key.

## 4. Data has a state

Data is not just there or missing. Trooper describes it with `StatefulData`, and `switch`
makes sure you handle every case:

<!-- snippet: packages/trooper/example/guide/getting_started.dart#describe -->
```dart
String describe(StatefulData<String> state) => switch (state) {
  DataInitial() => 'Nothing requested yet',
  DataLoading() => 'Loading...',
  DataRefreshing(:final data) => '$data (updating)',
  DataLoaded(:final data) => data,
  DataError(:final error) => 'Something went wrong: $error',
};
```

If you delete one of the lines, your program no longer compiles. That is intended: you cannot
forget the error case by accident.

## 5. Use it

<!-- snippet: packages/trooper/example/guide/getting_started.dart#use -->
```dart
final api = WeatherApi();
final weather = WeatherController(api);
await weather.initialize();

// Print every change of the data.
final subscription = weather.forecast['Hamburg'].watch().listen((state) {
  print(describe(state));
});

// The first call asks the server.
await weather.forecast['Hamburg'].get(());

// The second call is answered from the cache.
await weather.forecast['Hamburg'].get(());

// Updates arrive asynchronously. Wait for the last one before we stop.
await Future<void>.delayed(Duration.zero);
print('Server calls: ${api.calls}');

await subscription.cancel();
await weather.dispose();
```

The output is:

```text
Nothing requested yet
Loading...
Sunny in Hamburg
Server calls: 1
```

Two calls, one server request. The second answer came from the cache, which keeps a value for
one minute unless you configure something else.

To run the whole program, clone the repository and run:

```bash
dart pub get
cd packages/trooper
dart run example/guide/getting_started.dart
```

(`dart pub get` needs the Flutter SDK, because the repository also contains Flutter packages.)

## Three things to remember

1. **`get` asks, `watch` listens.** `get` returns the value once. `watch` reports every
   change, so screens usually watch.
2. **Always `dispose` what you create.** Disposing the controller stops everything it owns.
3. **Errors are thrown and reported.** `get` throws if the fetch fails, and watchers receive
   `DataError`. Use `try` around `get`.

## Next

- Change data on the server with a **mutation**, and keep state that only exists in your app
  with **local**: see the [building blocks](../../packages/trooper/README.md#the-7-core-building-blocks).
- Put it on a screen: [Team architecture](team-architecture.md).
