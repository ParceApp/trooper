import 'dart:async';

import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/source/joined_accessor.dart';
import 'package:trooper_flutter/src/source/selected_accessor.dart';

/// Small helpers for sources that a widget can show.
extension TrooperSource<T> on Accessor<T, ()> {
  /// Only the part of the data that [selector] returns.
  ///
  /// A widget that shows it rebuilds only when that part changed:
  ///
  /// ```dart
  /// TrooperBuilder(
  ///   c.cart.select((cart) => cart.items.length),
  ///   data: (context, count) => Badge(count),
  /// )
  /// ```
  ///
  /// An inline closure is fine. A new one on every build loads nothing again.
  Accessor<R, ()> select<R>(R Function(T data) selector) =>
      SelectedAccessor<R, T>(this, selector);

  /// This source and [other] together, as a record.
  ///
  /// It has data as soon as both have data. It is in error when one of them
  /// is, and a retry repeats only what failed.
  ///
  /// ```dart
  /// TrooperBuilder(
  ///   c.user.and(c.orders),
  ///   data: (context, both) {
  ///     final (user, orders) = both;
  ///     return Dashboard(user, orders);
  ///   },
  /// )
  /// ```
  Accessor<(T, B), ()> and<B>(Accessor<B, ()> other) =>
      JoinedAccessor<T, B>(this, other);

  /// Loads again and completes when that is done, even if it failed.
  ///
  /// Made for gestures. A failure is part of the state, so there is nothing to
  /// catch here:
  ///
  /// ```dart
  /// RefreshIndicator(onRefresh: c.feed.reload, child: FeedList(feed))
  /// ```
  ///
  /// Use [refresh] if you need the result or the error.
  Future<void> reload() async {
    try {
      await refresh(());
    } catch (_) {
      // Shown by whoever watches this source.
    }
  }
}
