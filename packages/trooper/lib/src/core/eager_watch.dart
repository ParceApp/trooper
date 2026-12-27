import 'package:trooper/src/config/trooper_config.dart';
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
