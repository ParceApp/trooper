import 'package:trooper/trooper.dart';

/// What a widget can show of a source at one moment.
final class Snapshot<T> {
  const Snapshot._(this.state, this.value, this.failures);

  /// The next moment of a source that was at [previous] and is now in [state].
  ///
  /// Data stays until it is replaced or cleared: a reload or a failure never
  /// takes away what is on the screen, even without a cache.
  factory Snapshot.after(Snapshot<T>? previous, StatefulData<T> state) {
    final value = switch (state) {
      // Invalidated or cleared, for example on logout: must not stay visible.
      DataInitial() => null,
      DataLoaded(:final data) || DataError(staleData: final data?) => (data,),
      DataLoading() || DataError() => previous?.value,
    };
    return Snapshot._(
      switch ((state, value)) {
        (DataLoading(:final progress), (final data,)) => DataRefreshing<T>(
          data,
          progress: progress,
        ),
        (DataError(:final error, :final stackTrace), (final data,)) =>
          DataError<T>(error, stackTrace: stackTrace, staleData: data),
        _ => state,
      },
      value,
      [if (state case final DataError<T> failure) failure],
    );
  }

  /// The state of the source. Once there was data, a reload is always
  /// [DataRefreshing] and a failure always carries stale data.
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
