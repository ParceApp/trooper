import 'dart:async';

import 'package:trooper_flutter/trooper_flutter.dart';

/// Records what the scope does with it.
class LoggingController extends TrooperController {
  LoggingController(this.log, {this.name = 'c', this.pauseTakes});

  final List<String> log;
  final String name;
  final Duration? pauseTakes;

  @override
  void onInit() => log.add('$name.init');
  @override
  Future<void> onPause() async {
    log.add('$name.pause');
    if (pauseTakes case final duration?) await Future<void>.delayed(duration);
  }

  @override
  void onResume() => log.add('$name.resume');
  @override
  void onRecover() => log.add('$name.recover');
  @override
  void onDispose() => log.add('$name.dispose');
}

class AuthController extends LoggingController {
  AuthController(super.log, {this.user = 'Ann'}) : super(name: 'auth');
  final String user;
}

class FeedController extends LoggingController {
  FeedController(super.log, this.auth) : super(name: 'feed');
  final AuthController auth;
}

class FakeFeedController extends FeedController {
  FakeFeedController() : super([], AuthController([]));
}

/// A server whose answers the test decides.
class FakeApi {
  /// Every request, in order.
  final List<String> requests = [];

  /// The next answers; without any, a request returns its own name.
  Object? failure;
  final Map<String, Object> answers = {};
  Completer<void>? gate;

  Future<T> call<T>(String request) async {
    requests.add(request);
    final failure = this.failure;
    if (gate case final gate?) await gate.future;
    if (failure != null) throw failure;
    return (answers[request] ?? request) as T;
  }
}

/// Every kind of source that a widget can show.
class ShopController extends TrooperController {
  ShopController(this.api, {this.config = const TrooperConfig()});

  final FakeApi api;
  final TrooperConfig config;

  late final feed = query<String, ()>(
    namespace: 'feed',
    fetch: (_) => api('feed'),
    config: config,
  );
  late final user = query<String, ()>(
    namespace: 'user',
    fetch: (_) => api('user'),
    config: config,
  );
  late final search = query<String, ({String term})>(
    namespace: 'search',
    fetch: (p) => api('search ${p.term}'),
    config: config,
  );
  late final items = keyedQuery<int, String, ()>(
    namespace: 'items',
    fetch: (id, _) => api('item $id'),
    config: config,
  );
  late final cart = local<List<String>, ()>(
    namespace: 'cart',
    initialValue: const [],
  );
  late final session = local<String?, ()>(
    namespace: 'session',
    initialValue: 'Ann',
  );
  late final save = mutation<String, ({String title})>(
    namespace: 'save',
    action: (p) => api('save ${p.title}'),
  );

  late final _page = query<List<String>, ({() filter, int page})>(
    namespace: 'pages',
    fetch: (p) => api('page ${p.page}'),
    config: const TrooperConfig.noCache(),
  );
  late final pages = loadMore<List<String>, (), int>(
    source: _page,
    initialPageParam: 1,
    nextPageParam: (last, all) => all.length < 3 ? all.length + 1 : null,
  );
}
