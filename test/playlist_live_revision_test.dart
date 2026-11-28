import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// A manager whose merged live list comes from the harness, the way the layout
/// and search fixtures supply theirs.
class _ReplacedList extends PlaylistManager {
  _ReplacedList(super.storage, super.db);
  List<Channel> rows = [];
  @override
  List<Channel> get channels => rows;
  @override
  List<Channel> get visibleLiveChannels => rows;
}

Channel _channel(String name) => Channel(
      id: 'p::c1',
      rawId: 'c1',
      playlistId: 'p',
      name: name,
      group: 'UK',
      url: 'https://example.invalid/c1',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PlaylistManager> newManager() async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = PlaylistManager(storage, CatalogDatabase());
    return manager;
  }

  test('a plain notify leaves the live revision alone', () async {
    final manager = await newManager();
    // Settle the first notify, which reports the initial (empty) catalogue.
    manager.notifyListeners();
    final live = manager.liveRevision;
    final change = manager.changeRevision;
    // Favourites, scores, loading phases and library metadata all land here.
    manager.notifyListeners();
    manager.notifyLibraryChanged();
    expect(manager.liveRevision, live,
        reason: 'Nothing about the channel list changed');
    expect(manager.changeRevision, greaterThan(change),
        reason: 'The UI still has to rebuild for those notifications');
    // With no channel loaded there is nothing to rename, so even the rename
    // path leaves the revision alone; the next test covers a real rename.
    manager.applyChannelNames();
    expect(manager.liveRevision, live);
  });

  test('an in-place rename outside applyChannelNames still bumps it', () async {
    final manager = await newManager();
    // Built before the baseline so construction itself is not what moves it.
    final channel = _channel('Provider name');
    manager.notifyListeners();
    final live = manager.liveRevision;
    manager.notifyListeners();
    expect(manager.liveRevision, live);
    // Direct field write, bypassing ChannelRenames.apply and the manager.
    channel.name = 'My channel';
    manager.notifyListeners();
    expect(manager.liveRevision, greaterThan(live),
        reason: 'A rename anywhere is new match input');
  });

  test('replacing the visible list bumps the live revision', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = _ReplacedList(storage, CatalogDatabase());
    manager.rows = [_channel('One')];
    manager.notifyListeners();
    final live = manager.liveRevision;
    manager.notifyListeners();
    expect(manager.liveRevision, live);
    // A list replaced outside the manager's sessions must still count.
    manager.rows = [];
    manager.notifyListeners();
    expect(manager.liveRevision, greaterThan(live),
        reason: 'Consumers read the merged list, not the sessions');
  });
}
