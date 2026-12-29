import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';

/// Stands in for your server.
class QuoteApi {
  int _calls = 0;

  Future<String> randomQuote() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return 'Quote number ${++_calls}';
  }
}

// #region controller
class QuoteController extends TrooperController {
  QuoteController(this._api);

  final QuoteApi _api;

  late final quote = query<String, ()>(
    namespace: 'quote',
    fetch: (_) => _api.randomQuote(),
  );
}
// #endregion

// #region main
void main() => runApp(
  TrooperScope(
    create: (context) => QuoteController(QuoteApi()),
    child: const MaterialApp(home: QuotePage()),
  ),
);
// #endregion

// #region page
class QuotePage extends StatelessWidget {
  const QuotePage({super.key});

  @override
  Widget build(BuildContext context) {
    final quote = context.trooper<QuoteController>().quote;
    return Scaffold(
      body: Center(child: TrooperBuilder(quote, data: (_, text) => Text(text))),
      floatingActionButton: FloatingActionButton(
        onPressed: quote.reload,
        child: const Icon(Icons.refresh),
      ),
    );
  }
}

// #endregion
