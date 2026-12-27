// The program built step by step in docs/guide/getting-started.md.
// Run it from packages/trooper: dart run example/guide/getting_started.dart
// #region program
import 'package:trooper/trooper.dart';

// #region api
/// Stands in for your server. It waits a moment, like a real network call.
class WeatherApi {
  int calls = 0;

  Future<String> forecast(String city) async {
    calls++;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return 'Sunny in $city';
  }
}
// #endregion

// #region controller
class WeatherController extends TrooperController {
  WeatherController(this.api);

  final WeatherApi api;

  late final forecast = keyedQuery<String, String, ()>(
    namespace: 'forecast',
    fetch: (city, _) => api.forecast(city),
  );
}
// #endregion

Future<void> main() async {
  // #region use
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
  // #endregion
}

// #region describe
String describe(StatefulData<String> state) => switch (state) {
  DataInitial() => 'Nothing requested yet',
  DataLoading() => 'Loading...',
  DataRefreshing(:final data) => '$data (updating)',
  DataLoaded(:final data) => data,
  DataError(:final error) => 'Something went wrong: $error',
};
// #endregion
// #endregion
