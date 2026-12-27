import 'package:trooper/trooper.dart';

// #region model
class User implements Persistable<User> {
  const User({required this.id, required this.name});

  factory User.fromJson(Map<String, dynamic> json) =>
      User(id: json['id'] as int, name: json['name'] as String);

  final int id;
  final String name;

  @override
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}
// #endregion

enum AppTheme { light, dark }

/// Stands in for the server.
class Api {
  bool isOnline = true;

  Future<User> getProfile() async {
    if (!isOnline) throw StateError('No connection');
    return const User(id: 1, name: 'Alice');
  }
}

// #region controller
class SettingsController extends TrooperController {
  SettingsController(this._api, this._storage);

  final Api _api;
  final StorageBackend _storage;

  // Shown at once after a restart, even without a connection.
  late final profile = query<User, ()>(
    namespace: 'profile',
    fetch: (_) => _api.getProfile(),
    persist: _storage.json(User.fromJson),
  );

  late final theme = local<AppTheme, ()>(
    namespace: 'theme',
    initialValue: .light,
    persist: _storage.enumeration(AppTheme.values),
  );

  // Most troopers need no storage: leave persist out.
  late final selectedTab = local<int, ()>(
    namespace: 'selected_tab',
    initialValue: 0,
  );
}
// #endregion

void main() async {
  final api = Api();
  // Keeps everything in memory. An app uses a storage on the device instead,
  // see "Persistence & Sensitive Data" in the README.
  final storage = InMemoryStorageBackend();

  print('First start');
  final first = SettingsController(api, storage);
  await first.profile.get(());
  await first.theme.setAsync(.dark, ());
  first.selectedTab.set(2, ());
  await first.dispose();

  print('Second start, without a connection');
  api.isOnline = false;
  final second = SettingsController(api, storage);
  print('  profile: ${(await second.profile.get(())).name}'); // Alice
  print('  theme:   ${(await second.theme.get(())).name}'); // dark
  print('  tab:     ${await second.selectedTab.get(())}'); // 0

  print('Logout');
  second.clearAll();
  await storage.clearPersisted();
  print('  entries: ${storage.count}'); // 0
  await second.dispose();
}
