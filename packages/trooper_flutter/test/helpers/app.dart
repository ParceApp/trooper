import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

/// Runs [test] with a controller that is disposed at the end.
///
/// Trooper cleans up with timers, so the widgets have to leave first.
extension ShopTester on WidgetTester {
  Future<void> show(Widget child) =>
      pumpWidget(MaterialApp(home: Scaffold(body: child)));

  /// Removes all widgets and disposes [controller].
  Future<void> finish(TrooperController controller) async {
    await pumpWidget(const SizedBox());
    controller.dispose().ignore();
    await pump(const Duration(minutes: 10));
  }
}

/// A builder that counts how often it runs.
class Counter {
  int count = 0;

  Widget Function(BuildContext, T) text<T>() => (context, value) {
    count++;
    return Text('$value');
  };
}
