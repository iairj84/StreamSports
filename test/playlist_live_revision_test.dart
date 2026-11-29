import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/playlist_session.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// A manager that counts how often anything asks for the merged live list.
class _CountingList extends PlaylistManager {
  _CountingList(super.storage, super.db);
  int mergedReads = 0;
  @override
  List<Channel> get channels {
    mergedReads++;
    return super.channels;
  }
}

/// A sessionless manager whose merged list comes from the harness, the way the
/// layout and search fixtures supply theirs.
class _ReplacedList extends _CountingList {
  _ReplacedList(super.storage, super.db);
  List<Channel> rows = [];
  @override
  List<Channel> get channels {
    mergedReads++;
    return rows;
  }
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

  test('an identical re-parse keeps the published channel list', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final session = PlaylistSession(
        profile: PlaylistProfile(
            id: 'p',
            name: 'Test',
            mode: 'm3u',
            createdAt: DateTime(2026),
            sortOrder: 0),
        storage: storage,
        catalogDb: CatalogDatabase(),
        favoriteIds: () => {},
        favoriteSeriesIds: () => {},
        onNotify: () {});
    final first = [_channel('One')];
    session.channels = first;
    final published = session.channels;

    // A sync parses fresh objects with the same content.
    session.channels = [_channel('One')];
    expect(identical(session.channels, published), isTrue,
        reason: 'Nothing changed, so the live revision must not either');

    // A real change still replaces the list.
    session.channels = [_channel('One'), _channel('Two')];
    expect(identical(session.channels, published), isFalse);
    expect(session.channels.map((c) => c.name), ['One', 'Two']);
  });

  test('an identical M3U re-sync leaves the live revision unchanged',
      () async {
    var body = '#EXTM3U\n'
        '#EXTINF:-1 tvg-id="one" group-title="UK",One\n'
        'https://example.invalid/one\n'
        '#EXTINF:-1 tvg-id="two" group-title="UK",Two\n'
        'https://example.invalid/two\n';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType =
          ContentType('audio', 'x-mpegurl');
      request.response.write(body);
      await request.response.close();
    });

    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = _CountingList(storage, CatalogDatabase());
    addTearDown(manager.dispose);
    await manager.addPlaylist(PlaylistProfile(
        id: 'p',
        name: 'Test',
        mode: 'm3u',
        m3uUrl: 'http://127.0.0.1:${server.port}/list',
        createdAt: DateTime(2026),
        sortOrder: 0));
    await manager.loadPlaylist('p');
    expect(manager.channels, hasLength(2));
    final live = manager.liveRevision;
    final firstChannel = manager.channels.first;

    // Refresh with the same bytes: the provider changed nothing.
    await manager.loadPlaylist('p');
    expect(manager.liveRevision, live,
        reason: 'A sync that parsed identical channels is not a new catalogue');
    expect(identical(manager.channels.first, firstChannel), isTrue,
        reason: 'The list readers already hold stays in place');

    // Notifications in between must not rebuild the whole catalogue either:
    // the stamp compares the sessions, it does not merge them to look at it.
    final reads = manager.mergedReads;
    manager.notifyListeners();
    manager.notifyListeners();
    manager.notifyLibraryChanged();
    expect(manager.mergedReads, reads,
        reason: 'A notification must not build every channel to compare it');

    // A changed playlist still counts, so the guard cannot hide real updates.
    body += '#EXTINF:-1 tvg-id="three" group-title="UK",Three\n'
        'https://example.invalid/three\n';
    await manager.loadPlaylist('p');
    expect(manager.liveRevision, greaterThan(live));
    expect(manager.channels, hasLength(3));
  });

  test('a sessionless manager still notices its supplied list', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final manager = _ReplacedList(storage, CatalogDatabase());
    manager.rows = [_channel('One')];
    manager.notifyListeners();
    final live = manager.liveRevision;
    manager.notifyListeners();
    expect(manager.liveRevision, live);
    // With no session to walk the supplied list is the only truth, so it is
    // the one case the stamp still reads - and an emptied one must count.
    manager.rows = [];
    manager.notifyListeners();
    expect(manager.liveRevision, greaterThan(live),
        reason: 'A harness that drops every channel is a new catalogue');
  });
}
