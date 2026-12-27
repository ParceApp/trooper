import 'package:flutter/foundation.dart';
import 'package:trooper/trooper.dart';

/// What a widget can show of a source at one moment.
@immutable
final class Snapshot<T> {
  const Snapshot(this.state, this.value);

  /// The state of the source. Once there was data, a reload is always
  /// [DataRefreshing] and a failure always carries stale data.
  final StatefulData<T> state;

  /// The data to show, if any. A record, because the data may be `null`.
  final (T,)? value;

  @override
  bool operator ==(Object other) =>
      other is Snapshot<T> && other.state == state && other.value == value;

  @override
  int get hashCode => Object.hash(state, value);
}
