import 'package:trooper/src/config/trooper_config.dart';
import 'package:trooper/src/state/data_metadata.dart';
import 'package:trooper/src/state/stateful_data.dart';

/// Whether an eager watch has to load, given the visible [state].
///
/// While someone watches already, neither a failure nor a missing cache is a
/// reason: a widget that watches in its build method would load forever.
bool needsLoad(
  StatefulData<Object?> state, {
  required bool isWatched,
  required TrooperConfig config,
  required bool Function() isStale,
}) => switch (state) {
  DataInitial() => true,
  DataError() => !isWatched,
  _ => config.hasCache ? isStale() : !isWatched,
};

/// Whether [state] shows loaded data that is too old and nothing loads yet.
///
/// Reads the age from the state, because pausing removes expired entries from
/// the cache. A value written with `set()` is not outdated: the server may not
/// know it yet.
bool isOutdated(StatefulData<Object?> state) =>
    state is DataLoaded &&
    state is! DataRefreshing &&
    (state.metadata?.isStale ?? false) &&
    state.metadata?.source != DataSource.local;
