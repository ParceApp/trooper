import 'package:trooper/src/state/stateful_data.dart';

/// The data that a screen shows for a state.
extension VisibleData<T> on StatefulData<T> {
  /// Like [dataOrNull], but includes the data kept next to an error.
  T? get visibleData => switch (this) {
    DataError<T>(:final staleData) => staleData,
    _ => dataOrNull,
  };

  /// Whether a screen shows data for this state, which may be `null`.
  ///
  /// A `null` next to an error counts as no data.
  bool get hasVisibleData => this is DataLoaded<T> || visibleData != null;
}
