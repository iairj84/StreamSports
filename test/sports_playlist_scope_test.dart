import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/sports_automatic_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

Channel _channel(String playlistId, String id, String name) => Channel(
      id: '$playlistId::$id',
      rawId: id,
      playlistId: playlistId,
      name: name,
      group: 'Sports',
      url: 'https://example.invalid/never-opened',
    );

/// A manager whose playlists are fixed: `big` has Sports search switched off,
/// `small` does not.
class _Playlists extends PlaylistManager {
  _Playlists(StorageService storage) : super(storage, CatalogDatabase());

  final all = [
    _channel('big', 'espn', 'ESPN'),
    _channel('big', 'fs1', 'FS1'),
    _channel('small', 'btn', 'BTN'),
  ];
  final off = {'big'};

  @override
  List<Channel> get visibleLiveChannels => all;

  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      playlistId == null
          ? all
          : all.where((c) => c.playlistId == playlistId).toList();

  @override
  bool isSearchedInSports(String playlistId) => !off.contains(playlistId);

  @override
  Set<String> get sportsSearchExcludedPlaylistIds => off;
}

ChannelMatch _match(Channel channel, MatchReason reason) =>
    ChannelMatch(channel, reason, 500);

PlaylistProfile _profile({bool includeSports = true}) => PlaylistProfile(
      id: 'big',
      name: 'Big provider',
      mode: 'm3u',
      m3uUrl: 'https://example.invalid/list.m3u',
      sortOrder: 0,
      createdAt: DateTime.utc(2026, 1, 1),
      includeSports: includeSports,
    );

void main() {
  late _Playlists playlist;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    playlist = _Playlists(storage);
  });

  List<String> ids(List<Channel> channels) =>
      [for (final c in channels) c.id];

  test('the hub still indexes a switched-off playlist for hand search', () {
    expect(ids(SportsChannelMatcher.matchChannels(playlist)),
        orderedEquals(['big::espn', 'big::fs1', 'small::btn']));
    // Manual search reads the same index, so the switched-off channel is found.
    expect(playlist.visibleLiveChannels.where((c) => c.name == 'ESPN'),
        isNotEmpty);
  });

  test('automatic suggestions drop a switched-off playlist', () {
    final rows = automaticSportsMatches({
      'game': [_match(playlist.all[0], MatchReason.guide)],
    }, playlist);
    expect(rows['game'], isEmpty);
  });

  test('a switched-off playlist keeps its place when the viewer picked it', () {
    final rows = automaticSportsMatches({
      'game': [
        _match(playlist.all[0], MatchReason.pick),
        _match(playlist.all[1], MatchReason.name),
      ],
    }, playlist);
    expect([for (final m in rows['game']!) m.channel.id], ['big::espn']);
  });

  test('a searched playlist passes through untouched', () {
    final rows = {'game': [_match(playlist.all[2], MatchReason.guide)]};
    expect(identical(automaticSportsMatches(rows, playlist), rows), isTrue);
  });

  test('the flag survives storage and defaults to searched when absent', () {
    final restored =
        PlaylistProfile.fromJson(_profile(includeSports: false).toJson());
    expect(restored.includeSports, isFalse);

    final saved = _profile().toJson()..remove('includeSports');
    expect(PlaylistProfile.fromJson(saved).includeSports, isTrue);

    expect(_profile().copyWith(includeSports: false).includeSports, isFalse);
    expect(_profile(includeSports: false).copyWith().includeSports, isFalse);
  });
}
