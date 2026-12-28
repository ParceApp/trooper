import 'package:trooper/trooper.dart';

/// What a widget can show of a source at one moment.
final class Snapshot<T> {
  const Snapshot._(this.state, this.value, this.failures);

  /// The next moment of a source that was at [previous] and is now in [state].
  ///
  /// Old data is shown exactly as long as the source still has it. That is
  /// decided by the `stalePolicy` in the controller, never by the widget.
  factory Snapshot.after(Snapshot<T>? previous, StatefulData<T> state) =>
      Snapshot._(
        state,
        switch ((state, previous?.value)) {
          (DataLoaded(:final data) || DataError(staleData: final data?), _) => (
            data,
          ),
          // An error cannot say that the old data was `null`.
          (DataError(), (null,) && final value) => value,
          _ => null,
        },
        [if (state case final DataError<T> failure) failure],
      );

  /// The state of the source.
  final StatefulData<T> state;

  /// The data to show, if any. A record, because the data may be `null`.
  final (T,)? value;

  /// What failed and has not loaded again yet, one entry per source.
  final List<DataError<Object?>> failures;

  /// The failures that [previous] did not have.
  Iterable<DataError<Object?>> failuresSince(Snapshot<Object?> previous) =>
      failures.where((failure) => !previous.failures.contains(failure));

  /// The same moment with the part of the data that [selector] returns.
  Snapshot<R> map<R>(R Function(T data) selector) {
    final value = switch (this.value) {
      (final data,) => (selector(data),),
      null => null,
    };
    return Snapshot._(
      switch (state) {
        DataInitial() => DataInitial<R>(),
        DataLoading(:final progress) => DataLoading<R>(progress: progress),
        DataRefreshing(:final progress, :final metadata) => DataRefreshing<R>(
          value!.$1,
          progress: progress,
          metadata: metadata,
        ),
        DataLoaded(:final metadata) => DataLoaded<R>(
          value!.$1,
          metadata: metadata,
        ),
        DataError(:final error, :final stackTrace) => DataError<R>(
          error,
          stackTrace: stackTrace,
          staleData: value?.$1,
        ),
      },
      value,
      failures,
    );
  }

  /// This moment and that of another source as one.
  Snapshot<(T, B)> and<B>(Snapshot<B> other) {
    final value = switch ((this.value, other.value)) {
      ((final a,), (final b,)) => ((a, b),),
      _ => null,
    };
    final failures = [...this.failures, ...other.failures];
    return Snapshot._(
      switch ((state, other.state)) {
        _ when failures.isNotEmpty => DataError<(T, B)>(
          failures.first.error,
          stackTrace: failures.first.stackTrace,
          staleData: value?.$1,
        ),
        (DataInitial(), DataInitial()) => DataInitial<(T, B)>(),
        (DataRefreshing(), _) || (_, DataRefreshing()) when value != null =>
          DataRefreshing<(T, B)>(value.$1),
        _ when value != null => DataLoaded<(T, B)>(value.$1),
        _ => DataLoading<(T, B)>(),
      },
      value,
      failures,
    );
  }
}
