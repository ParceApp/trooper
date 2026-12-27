import 'package:trooper/src/state/stateful_data.dart';

/// The data that a screen shows for a state.
extension VisibleData<T> on StatefulData<T> {
  /// Like [dataOrNull], but includes the data kept next to an error.
  T? get visibleData => switch (this) {
    DataError<T>(:final staleData) => staleData,
    _ => dataOrNull,
  };
}
