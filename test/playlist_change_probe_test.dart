import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';

/// Answers the "did the provider change anything?" question from a field, and
/// records what the probe decided to download.
class _ProbePlaylist extends PlaylistManager {
  _ProbePlaylist(super.storage, super.catalogDb);

  String? fingerprint;
  int probes = 0;
  final refreshed = <String>[];
  final catalogueProbes = <String>[];

  @override
  Future<String?> probeFingerprint(PlaylistProfile profile) async {
    probes++;
    return fingerprint;
  }

  @override
  Future<bool> probeCataloguePlaylist(PlaylistProfile profile) async {
    catalogueProbes.add(profile.id);
    return false;
  }

  @override
  Future<void> loadPlaylist(String playlistId) async =>
      refreshed.add(playlistId);
}

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('The probe must not be exercised here');
}

PlaylistProfile _m3u(String id,
        {bool enabled = true, int frequencyHours = 24, int sort = 0}) =>
    PlaylistProfile(
        id: id,
        name: id,
        mode: 'm3u',
        m3uUrl: 'https://example.invalid/$id',
        enabled: enabled,
        sortOrder: sort,
        syncFrequencyHours: frequencyHours,
        createdAt: DateTime(2026));

PlaylistProfile _xtream(String id,
        {bool enabled = true, int frequencyHours = 24, int sort = 0}) =>
    PlaylistProfile(
        id: id,
        name: id,
        mode: 'xtream',
        enabled: enabled,
        sortOrder: sort,
        syncFrequencyHours: frequencyHours,
        createdAt: DateTime(2026));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    HttpOverrides.global = _NoNetwork();
    SharedPreferences.setMockInitialValues({
      AppConstants.keyMigratedToMultiPlaylist: true,
      AppConstants.keyFavoritesDbReconciled: true,
    });
  });
  tearDown(() => HttpOverrides.global = null);

  Future<StorageService> storage(List<PlaylistProfile> profiles) async {
    final value = StorageService();
    await value.init();
    await value.setPlaylists(profiles);
    // Freshly downloaded: the schedule has nothing to do, so only the probe
    // can cause a request.
    for (final profile in profiles) {
      await value.setLastFullSyncAt(profile.id, DateTime.now());
    }
    return value;
  }

  Future<void> letTheIntervalPass(StorageService store, String id) =>
      store.setLastContentCheck(
          id, DateTime.now().subtract(const Duration(minutes: 21)));

  test('a changed M3U file is downloaded once', () async {
    final store = await storage([_m3u('games')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1000 -';

    // The first probe of an existing install records what is already there
    // instead of downloading it a second time.
    await playlist.probeForContentChanges();
    expect(playlist.refreshed, isEmpty);
    expect(store.getContentSignature('games'), 'm3u 1000 -');

    // A channel added inside an existing category changes the file's length.
    await letTheIntervalPass(store, 'games');
    playlist.fingerprint = 'm3u 1200 -';
    await playlist.probeForContentChanges();

    expect(playlist.refreshed, ['games']);
    expect(store.getContentSignature('games'), 'm3u 1200 -',
        reason: 'The next probe compares against what the app now holds, not '
            'the value that triggered this download');

    playlist.dispose();
  });

  test('an unchanged file costs no download', () async {
    final store = await storage([_m3u('games')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1000 -';
    await playlist.probeForContentChanges();

    await letTheIntervalPass(store, 'games');
    await playlist.probeForContentChanges();

    expect(playlist.probes, 2);
    expect(playlist.refreshed, isEmpty);

    playlist.dispose();
  });

  test('a panel that answers no validators keeps the interval alone',
      () async {
    final store = await storage([_m3u('opaque')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());

    await playlist.probeForContentChanges();
    await letTheIntervalPass(store, 'opaque');
    await playlist.probeForContentChanges();

    expect(playlist.refreshed, isEmpty);
    expect(store.getContentSignature('opaque'), isNull,
        reason: 'Nothing to compare means nothing to act on; the scheduled '
            'download still covers this playlist');

    playlist.dispose();
  });

  test('the probe waits out its interval between checks', () async {
    final store = await storage([_m3u('games')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1000 -';

    await playlist.probeForContentChanges();
    await playlist.probeForContentChanges();

    expect(playlist.probes, 1,
        reason: 'Resuming the app ten times in five minutes must not become '
            'ten requests');

    playlist.dispose();
  });

  test('a playlist already due for its update is left to the schedule',
      () async {
    final store = await storage([_m3u('games', frequencyHours: 12)]);
    await store.setLastFullSyncAt(
        'games', DateTime.now().subtract(const Duration(hours: 20)));
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1200 -';

    await playlist.probeForContentChanges();

    expect(playlist.probes, 0);
    expect(playlist.refreshed, isEmpty,
        reason: 'The schedule is about to download it anyway');

    playlist.dispose();
  });

  test('a disabled playlist is never asked', () async {
    final store = await storage([_m3u('games', enabled: false)]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1200 -';

    await playlist.probeForContentChanges();

    expect(playlist.probes, 0);
    expect(playlist.refreshed, isEmpty);

    playlist.dispose();
  });

  test('a catalogue playlist is asked about one category, not its file',
      () async {
    final store = await storage([_xtream('panel')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());

    await letTheIntervalPass(store, 'panel');
    await playlist.probeForContentChanges();

    expect(playlist.catalogueProbes, ['panel']);
    expect(playlist.probes, 0,
        reason: 'A panel has no file validators; its session asks a category');
    expect(playlist.refreshed, isEmpty);

    playlist.dispose();
  });

  test('the probe waits while a stream plays and runs on the next check',
      () async {
    final store = await storage([_m3u('games')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1000 -';
    await playlist.probeForContentChanges();

    await letTheIntervalPass(store, 'games');
    var playing = true;
    playlist.playbackBusy = () => playing;
    playlist.fingerprint = 'm3u 1200 -';
    await playlist.probeForContentChanges();

    expect(playlist.probes, 1,
        reason: 'A list swap while a stream plays could stutter the picture');
    expect(playlist.refreshed, isEmpty);

    playing = false;
    await playlist.probeForContentChanges();
    expect(playlist.probes, 3,
        reason: 'The held probe checks, then confirms the new fingerprint');
    expect(playlist.refreshed, ['games']);

    playlist.dispose();
  });

  test('playback starting mid-probe holds the remaining playlists', () async {
    final store = await storage([_m3u('one'), _m3u('two')]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    playlist.fingerprint = 'm3u 1000 -';
    await letTheIntervalPass(store, 'one');
    await letTheIntervalPass(store, 'two');
    final before = store.getLastContentCheck('two');
    playlist.playbackBusy = () => playlist.probes >= 1;

    await playlist.probeForContentChanges();

    expect(playlist.probes, 1,
        reason: 'The second playlist waits once a stream starts');
    expect(store.getLastContentCheck('two'), before,
        reason: 'The held playlist keeps its old check time');
    playlist.dispose();
  });

  test('PlaybackService wires playbackBusy to the playlist manager', () async {
    const wakelock =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(wakelock,
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
    final store = await storage([]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());
    final playback = PlaybackService(store, playlist);
    addTearDown(() {
      playback.currentChannel = null;
      playback.dispose();
      playlist.dispose();
    });

    expect(playlist.playbackBusy?.call(), isFalse);
    playback.currentChannel = Channel(
        id: 'p1::live',
        rawId: 'live',
        playlistId: 'p1',
        name: 'One',
        group: 'News',
        url: 'https://example.invalid/one');
    expect(playlist.playbackBusy?.call(), isTrue);
  });

  test('a catalogue playlist the schedule is about to fetch is left alone',
      () async {
    final store = await storage([_xtream('panel', frequencyHours: 12)]);
    await store.setLastFullSyncAt(
        'panel', DateTime.now().subtract(const Duration(hours: 20)));
    final playlist = _ProbePlaylist(store, CatalogDatabase());

    await playlist.probeForContentChanges();

    expect(playlist.catalogueProbes, isEmpty,
        reason: 'The schedule is about to download it anyway');

    playlist.dispose();
  });

  test('a disabled catalogue playlist is never asked', () async {
    final store = await storage([_xtream('panel', enabled: false)]);
    final playlist = _ProbePlaylist(store, CatalogDatabase());

    await letTheIntervalPass(store, 'panel');
    await playlist.probeForContentChanges();

    expect(playlist.catalogueProbes, isEmpty);

    playlist.dispose();
  });
}
