import 'package:trooper/trooper.dart';

class Order implements Persistable<Order> {
  const Order(this.item);

  factory Order.fromJson(Map<String, dynamic> json) =>
      Order(json['item'] as String);

  final String item;

  @override
  Map<String, dynamic> toJson() => {'item': item};
}

enum AppTheme { light, dark }

/// Stands in for the server.
class Api {
  Future<List<Order>> getOrders() async => [const Order('Shoes')];

  Future<List<String>> findProducts(String term) async => ['$term (red)'];
}

// #region simple
class ShopController extends TrooperController {
  ShopController(this._api, this._storage) : super(clearWith: _storage);

  final Api _api;
  final StorageBackend _storage;

  // Deleted on logout.
  late final orders = query<List<Order>, ()>(
    namespace: 'orders',
    fetch: (_) => _api.getOrders(),
    persist: _storage.jsonList(Order.fromJson),
  );

  // Stays on the device.
  late final theme = local<AppTheme>(
    namespace: 'theme',
    initialValue: .light,
    persist: _storage.scope('device').enumeration(AppTheme.values),
  );

  // Only in memory. Emptied on logout because of clearWith.
  late final search = query<List<String>, ({String term})>(
    namespace: 'search',
    fetch: (param) => _api.findProducts(param.term),
  );
}
// #endregion

// #region scopes
class ScopedShopController extends TrooperController {
  ScopedShopController(this._api, {required this.session, required this.device})
    : super(clearWith: session);

  final Api _api;
  final StorageBackend session;
  final StorageBackend device;

  late final orders = query<List<Order>, ()>(
    namespace: 'orders',
    fetch: (_) => _api.getOrders(),
    persist: session.jsonList(Order.fromJson),
  );

  late final theme = local<AppTheme>(
    namespace: 'theme',
    initialValue: .light,
    persist: device.enumeration(AppTheme.values),
  );
}
// #endregion

void main() async {
  // An app uses a storage on the device instead.
  final storage = InMemoryStorageBackend();

  print('Simple: storage.clear()');
  final shop = ShopController(Api(), storage);
  await shop.orders.get(());
  await shop.search.get((term: 'Shoes'));
  await shop.theme.setAsync(.dark);
  await storage.clear();
  print('  orders: ${shop.orders.currentData()}'); // null
  print('  search: ${shop.search.currentData()}'); // null
  print('  theme:  ${shop.theme.currentData()?.name}'); // dark
  await shop.dispose();

  print('With named scopes: session.clear()');
  final session = storage.scope('session');
  final device = storage.scope('device');
  final scoped = ScopedShopController(Api(), session: session, device: device);
  await scoped.orders.get(());
  print('  theme:  ${(await scoped.theme.get(())).name}'); // dark
  await session.clear();
  print('  orders: ${scoped.orders.currentData()}'); // null
  print('  theme:  ${scoped.theme.currentData()?.name}'); // dark
  await scoped.dispose();
}
