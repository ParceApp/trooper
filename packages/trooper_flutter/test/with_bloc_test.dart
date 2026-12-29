import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trooper_bloc/trooper_bloc.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

import 'helpers/controllers.dart';

/// Both packages imported without prefixes: no name may clash.
void main() {
  testWidgets('a cubit and a builder share one source and one request', (
    tester,
  ) async {
    final api = FakeApi();
    await tester.pumpWidget(
      MaterialApp(
        home: TrooperScope(
          create: (_) => ShopController(api),
          child: BlocProvider(
            create: (context) => _HeadlineTubit(context.trooper()),
            child: Builder(
              builder: (context) => Column(
                children: [
                  Text(context.watch<_HeadlineTubit>().state),
                  TrooperBuilder(
                    context.trooper<ShopController>().feed,
                    data: (context, feed) => Text(feed),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    expect(find.text('FEED'), findsOneWidget);
    expect(api.requests, ['feed']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });
}

class _HeadlineTubit extends Tubit<String> {
  _HeadlineTubit(ShopController shop)
    : _headline = shop.feed.select((feed) => feed.toUpperCase()),
      super('');

  final Accessor<String, ()> _headline;
  late final Watched<String> _source = watch(_headline);

  @override
  List<Watched<Object?>> get sources => [_source];

  @override
  FutureOr<MatchResult> matchSources(Emit<String> emit) {
    if (_source.state case DataLoaded(:final data)) {
      emit(data);
      return .handled;
    }
    return .unhandled;
  }

  @override
  void onAnyLoading(Emit<String> emit) => emit('...');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      emit('$error');
}
