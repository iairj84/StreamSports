import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a plain notify leaves the live revision alone', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = PlaylistManager(storage, CatalogDatabase());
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
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = PlaylistManager(storage, CatalogDatabase());
    // Built before the baseline so construction itself is not what moves it.
    final channel = Channel(
      id: 'p::c1',
      rawId: 'c1',
      playlistId: 'p',
      name: 'Provider name',
      group: 'UK',
      url: 'https://example.invalid/c1',
    );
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
}
