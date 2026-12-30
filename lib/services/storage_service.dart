import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/channel.dart';
import '../models/custom_guide_source.dart';
import '../models/playlist_profile.dart';
import '../models/sports.dart';
import '../models/station.dart';
import '../utils/constants.dart';
import '../utils/live_rewind.dart';
import '../utils/multiview_frame_saver.dart';
import '../utils/playback_buffer.dart';
import '../utils/skip_step.dart';

/// Wraps [SharedPreferences] for small settings values, and the OS temp
/// directory for larger cached payloads (parsed playlist/catalog JSON) —
/// multi-MB strings don't belong in SharedPreferences' XML-backed store,
/// and living under the temp dir means the OS can reclaim them under
/// storage pressure with no worse outcome than "re-fetch from network".
class StorageService {
  late SharedPreferences _prefs;
  Directory? _cacheDir;

  /// Serializes every read-modify-write of the playlist list, so a settings
  /// edit and a background server/expiry/connection update cannot each write
  /// their own snapshot and drop the other's change.
  Future<void> _playlistWrites = Future<void>.value();

  /// Test seam: called before each preference write while
  /// [replaceRawPreferences] applies a staged replacement, so a test can
  /// simulate a storage failure part-way through and prove the rollback.
  @visibleForTesting
  void Function(String key, Object? value)? debugBeforeReplaceWrite;

  /// The staged-replacement key, exposed so a test can seed an interrupted
  /// replace and prove [init] finishes it.
  @visibleForTesting
  static const String pendingReplaceKey = AppConstants.keyPendingReplace;

  /// Retain the saved namespace from older installs so removing profile management
  /// never hides existing favorites, history or resume positions.
  String _activeViewerId = AppConstants.mainViewerId;

  /// Release tag the viewer asked the updater to stop offering.
  String? getSkippedUpdateVersion() =>
      _prefs.getString(AppConstants.keySkippedUpdateVersion);

  Future<void> setSkippedUpdateVersion(String? tag) async {
    if (tag == null || tag.isEmpty) {
      await _prefs.remove(AppConstants.keySkippedUpdateVersion);
      return;
    }
    await _prefs.setString(AppConstants.keySkippedUpdateVersion, tag);
  }

  /// When the in-app updater last checked GitHub for a newer build.
  DateTime? getLastUpdateCheck() {
    final millis = _prefs.getInt(AppConstants.keyLastUpdateCheck);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  Future<void> setLastUpdateCheck(DateTime at) =>
      _prefs.setInt(AppConstants.keyLastUpdateCheck, at.millisecondsSinceEpoch);

  /// Update channel the updater follows. Defaults to stable so a viewer who
  /// never opts in is never offered a beta.
  String getUpdateChannel() {
    final raw = _prefs.getString(AppConstants.keyUpdateChannel);
    return raw == AppConstants.updateChannelEarly
        ? AppConstants.updateChannelEarly
        : AppConstants.updateChannelStable;
  }

  Future<void> setUpdateChannel(String channel) async {
    await _prefs.setString(
      AppConstants.keyUpdateChannel,
      channel == AppConstants.updateChannelEarly
          ? AppConstants.updateChannelEarly
          : AppConstants.updateChannelStable,
    );
  }

  /// Whether a channel was ever stored, which is how a deliberate Stable
  /// choice is told apart from the untouched default.
  bool hasUpdateChannelChoice() =>
      _prefs.containsKey(AppConstants.keyUpdateChannel);

  String getMultiviewLayout() =>
      _prefs.getString('multiview_layout') ?? 'automatic';
  Future<void> setMultiviewLayout(String layout) async {
    await _prefs.setString('multiview_layout', layout);
  }

  bool getMultiviewFill() => _prefs.getBool('multiview_fill') ?? false;
  Future<void> setMultiviewFill(bool fill) async {
    await _prefs.setBool('multiview_fill', fill);
  }

  /// Settings > Playback > Multiview frame saver: auto (default), always, off.
  String getMultiviewFrameSaver() => normalizeMultiviewFrameSaver(
      _prefs.getString('multiview_frame_saver'));
  Future<void> setMultiviewFrameSaver(String mode) =>
      _prefs.setString('multiview_frame_saver', normalizeMultiviewFrameSaver(mode));

  /// Remote button remapping (Settings > Remote control): JSON
  /// `{"<physical key id>": {"action": "<id>", "label": "Media Play / pause"}}`.
  /// Null means nothing is remapped, which is the shipped default.
  String? getRemoteControlBindings() =>
      _prefs.getString('remote_control_bindings_v1');

  /// Player button remapping (Settings > Remote control > When watching):
  /// JSON `{"right": "backToGuide"}`. Null means the shipped defaults.
  String? getRemotePlaybackBindings() =>
      _prefs.getString('remote_playback_bindings_v1');

  Future<void> setRemotePlaybackBindings(String? json) async {
    if (json == null || json.isEmpty) {
      await _prefs.remove('remote_playback_bindings_v1');
      return;
    }
    await _prefs.setString('remote_playback_bindings_v1', json);
  }

  Future<void> setRemoteControlBindings(String? json) async {
    if (json == null || json.isEmpty) {
      await _prefs.remove('remote_control_bindings_v1');
      return;
    }
    await _prefs.setString('remote_control_bindings_v1', json);
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await _completePendingReplace();
    // Apply the fork's starting layout once, including existing installs.
    // Subsequent changes in Settings remain the user's choice.
    if (!(_prefs.getBool('iptv_classic_layout_v1') ?? false)) {
      await setPaletteId('classic_tv');
      await setGuideViewMode('timeline');
      await setGuideFullVideo(false);
      await setHideMovies(true);
      await setHideShows(true);
      await setHideMultiview(true);
      await setResumeLastChannelAtStartup(false);
      await setResumeLastChannelInGuide(true);
      await setShowResumePill(false);
      await _prefs.setBool('iptv_classic_layout_v1', true);
    }
    // Restore the library tabs once; later visibility choices are preserved.
    if (!(_prefs.getBool('iptv_library_tabs_v1') ?? false)) {
      await setHideMovies(false);
      await setHideShows(false);
      await _prefs.setBool('iptv_library_tabs_v1', true);
    }
    // Restore multiview once; subsequent visibility choices are preserved.
    if (!(_prefs.getBool('iptv_multiview_v1') ?? false)) {
      await setHideMultiview(false);
      await _prefs.setBool('iptv_multiview_v1', true);
    }
    _activeViewerId = _prefs.getString(AppConstants.keyActiveViewerId) ??
        AppConstants.mainViewerId;
    await _migrateSportsCoverage();
  }

  Future<void> _migrateSportsCoverage() async {
    final firstSelection = getSportsLeagues() == null;
    final key = _vk('sports_coverage_v92');
    if (_prefs.getBool(key) == true) return;
    const additions = ['eng.2', 'mma.ufc', 'mma.pfl'];
    await setSportsAddedLeagues(
        {...getSportsAddedLeagues(), ...additions}.toList());
    await setSportsLeagues({
      ...?getSportsLeagues(),
      if (getSportsLeagues() == null) ...kDefaultSportsLeagueIds,
      ...additions,
    }.toList());
    await setSportsChannelFilter('possible');
    if (firstSelection) await setSportsAllLeagues(true);
    await _prefs.setBool(key, true);
  }

  Future<Directory> _ensureCacheDir() async {
    final existing = _cacheDir;
    if (existing != null) return existing;
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/nox_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheDir = dir;
    return dir;
  }

  // --- Generic on-disk JSON cache -----------------------------------------

  Future<void> writeCacheFile(String name, String content) async {
    final dir = await _ensureCacheDir();
    await File('${dir.path}/$name.json').writeAsString(content);
  }

  /// Path of a cache file if it exists, for callers that read *and*
  /// decode it on a background isolate. [readCacheFile] reads on the
  /// calling isolate, and `File.readAsString` does its whole UTF-8 decode
  /// there as one uninterrupted task — measured on real hardware as ~43%
  /// of the main thread's time across a cold start, because the big cache
  /// files (live channels, EPG) are tens of MB and channel names full of
  /// non-ASCII (superscript "ᴴᴰ", "ᴿᴬᵂ"...) force the slow two-byte decode
  /// path. With Dart now sharing Android's main thread, a remote key press
  /// that lands during one of those decodes can wait past Android's 5s
  /// input timeout and get the app killed as not responding. Handing the
  /// isolate a path instead also avoids copying the whole decoded string
  /// into it, which `compute(decode, rawString)` did on the main thread too.
  Future<String?> cacheFilePath(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    return await file.exists() ? file.path : null;
  }

  Future<String?> readCacheFile(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    if (!await file.exists()) return null;
    try {
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteCacheFile(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    if (await file.exists()) {
      await file.delete();
    }
  }

  // --- Multi-playlist list --------------------------------------------------

  String? getPortalCacheIdentity(String id) =>
      _prefs.getString('portal_cache_identity_$id');
  Future<void> setPortalCacheIdentity(String id, String? identity) async {
    final key = 'portal_cache_identity_$id';
    if (identity == null) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, identity);
    }
  }

  /// The saved profiles, or as many of them as this build can read.
  ///
  /// A corrupt entry must never make the app unlaunchable: restore, device
  /// transfer and a plain storage fault all write here, and `PlaylistManager`
  /// rebuilding from the result has no recovery path of its own. Unreadable
  /// entries are skipped (the rest of the configuration still loads) and
  /// reported only to the log, because the alternative is a startup screen that
  /// Retry cannot fix.
  List<PlaylistProfile> getPlaylists() {
    final raw = _prefs.getString(AppConstants.keyPlaylists);
    if (raw == null || raw.isEmpty) return [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      debugPrint('StorageService: playlists are not valid JSON '
          '(${e.runtimeType}); starting without them.');
      return [];
    }
    if (decoded is! List) {
      debugPrint('StorageService: playlists are not a list; starting without '
          'them.');
      return [];
    }
    final profiles = <PlaylistProfile>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      try {
        profiles.add(PlaylistProfile.fromJson(
            entry.map((key, value) => MapEntry('$key', value))));
      } catch (e) {
        debugPrint('StorageService: skipping an unreadable playlist entry '
            '(${e.runtimeType}).');
      }
    }
    return profiles;
  }

  Future<void> setPlaylists(List<PlaylistProfile> playlists) =>
      _prefs.setString(AppConstants.keyPlaylists,
          jsonEncode(playlists.map((p) => p.toJson()).toList()));

  /// Read-modify-write the playlist list as one serialized operation. [change]
  /// receives the freshest stored list, so concurrent writers compose instead
  /// of overwriting each other. Changes run one at a time in call order.
  Future<List<PlaylistProfile>> updatePlaylists(
    List<PlaylistProfile> Function(List<PlaylistProfile> current) change,
  ) {
    final completer = Completer<List<PlaylistProfile>>();
    _playlistWrites = _playlistWrites.then((_) async {
      try {
        final current = getPlaylists();
        final next = change(current);
        if (!identical(next, current)) await setPlaylists(next);
        completer.complete(next);
      } catch (e, stackTrace) {
        completer.completeError(e, stackTrace);
      }
    });
    return completer.future;
  }

  /// Serialized single-profile update: [change] receives the freshest stored
  /// profile and returns the one to save. Returns null when the profile is
  /// gone (removed by another writer).
  Future<PlaylistProfile?> updatePlaylist(
    String id,
    PlaylistProfile Function(PlaylistProfile current) change,
  ) async {
    PlaylistProfile? saved;
    await updatePlaylists((current) {
      final index = current.indexWhere((p) => p.id == id);
      if (index < 0) return current;
      final next = change(current[index]);
      saved = next;
      return [
        ...current.sublist(0, index),
        next,
        ...current.sublist(index + 1),
      ];
    });
    return saved;
  }

  bool getMigratedToMultiPlaylist() =>
      _prefs.getBool(AppConstants.keyMigratedToMultiPlaylist) ?? false;
  Future<void> setMigratedToMultiPlaylist(bool value) =>
      _prefs.setBool(AppConstants.keyMigratedToMultiPlaylist, value);

  // --- Legacy single-playlist scalars — read-only, migration use only ------
  // See AppConstants' doc comment on these keys: nothing writes any of these
  // anymore, they only feed PlaylistManager._migrateLegacySinglePlaylist.

  List<String> getLibraryBrowseSelection(bool series) =>
      _prefs.getStringList(
          'library_browse_${_activeViewerId}_${series ? 'series' : 'movies'}') ??
      const [];

  Future<void> setLibraryBrowseSelection(bool series, List<String> selection) =>
      _prefs.setStringList(
          'library_browse_${_activeViewerId}_${series ? 'series' : 'movies'}',
          selection);

  String? getLegacyM3uUrl() => _prefs.getString(AppConstants.keyM3uUrl);
  String? getLegacyEpgUrl() => _prefs.getString(AppConstants.keyEpgUrl);
  String getLegacyPlaylistMode() =>
      _prefs.getString(AppConstants.keyPlaylistMode) ?? 'm3u';
  String? getLegacyXtreamServer() =>
      _prefs.getString(AppConstants.keyXtreamServer);
  String? getLegacyXtreamUsername() =>
      _prefs.getString(AppConstants.keyXtreamUsername);
  String? getLegacyXtreamPassword() =>
      _prefs.getString(AppConstants.keyXtreamPassword);
  bool getLegacyPlaylistEnabled() =>
      _prefs.getBool(AppConstants.keyPlaylistEnabled) ?? true;
  Set<String> getLegacyHiddenGroups() =>
      (_prefs.getStringList(AppConstants.keyHiddenGroups) ?? []).toSet();
  Set<String> getLegacyFavoritedGroups() =>
      (_prefs.getStringList(AppConstants.keyFavoritedGroups) ?? []).toSet();
  int getLegacySyncFrequencyDays() =>
      _prefs.getInt(AppConstants.keySyncFrequencyDays) ??
      AppConstants.legacyDefaultSyncFrequencyDays;
  DateTime? getLegacyLastFullSyncAt() {
    final raw = _prefs.getString(AppConstants.keyLastFullSyncAt);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  int getRefreshInterval() {
    final stored = _prefs.getInt(AppConstants.keyRefreshInterval);
    // A pre-database install could hold any 15-120 min value; anything that
    // is not one of the current options falls back to the default.
    return AppConstants.refreshIntervalOptions.contains(stored)
        ? stored!
        : AppConstants.defaultRefreshIntervalMinutes;
  }

  Future<void> setRefreshInterval(int minutes) =>
      _prefs.setInt(AppConstants.keyRefreshInterval, minutes);

  /// Settings > General: refresh every enabled playlist from its provider at
  /// launch. The guide keeps its own update schedule.
  bool getUpdatePlaylistsAtStartup() =>
      _prefs.getBool(AppConstants.keyUpdatePlaylistsAtStartup) ?? false;
  Future<void> setUpdatePlaylistsAtStartup(bool value) =>
      _prefs.setBool(AppConstants.keyUpdatePlaylistsAtStartup, value);

  /// Whether the old device-wide startup switch has already been copied onto
  /// each playlist's own [PlaylistProfile.refreshAtStartup].
  bool getStartupRefreshMigrated() =>
      _prefs.getBool(AppConstants.keyStartupRefreshMigrated) ?? false;
  Future<void> setStartupRefreshMigrated() =>
      _prefs.setBool(AppConstants.keyStartupRefreshMigrated, true);

  /// Settings > Playback & preferences: buffering preset id for the main
  /// player. An unknown or absent value falls back to the shipped tuning.
  String getPlaybackBuffer() {
    final stored = _prefs.getString(AppConstants.keyPlaybackBuffer);
    return stored != null && playbackBufferPresetIds.contains(stored)
        ? stored
        : 'auto';
  }

  Future<void> setPlaybackBuffer(String id) =>
      _prefs.setString(AppConstants.keyPlaybackBuffer, id);

  /// Settings > Playback > Live buffer, in ms: 0 off, -1 Gradual. An unknown
  /// stored value falls back to off.
  int getLiveBufferMs() {
    final stored = _prefs.getInt(AppConstants.keyLiveBufferMs);
    return liveBufferChoices.any((choice) => choice.$1 == stored) ? stored! : 0;
  }

  Future<void> setLiveBufferMs(int ms) =>
      _prefs.setInt(AppConstants.keyLiveBufferMs, ms);

  /// Settings > Playback > Live TV pause & rewind, in minutes. 0 is off;
  /// an unknown stored value falls back to the 30-minute default.
  int getLiveRewindMinutes() {
    final stored = _prefs.getInt(AppConstants.keyLiveRewindMinutes);
    return liveRewindChoices.any((choice) => choice.$1 == stored)
        ? stored!
        : defaultLiveRewindMinutes;
  }

  Future<void> setLiveRewindMinutes(int minutes) =>
      _prefs.setInt(AppConstants.keyLiveRewindMinutes, minutes);

  /// Settings > Playback > Skip buttons, in seconds. An unknown stored value
  /// falls back to 10 seconds.
  int getSkipSeconds() {
    final stored = _prefs.getInt(AppConstants.keySkipSeconds);
    return isValidSkipSeconds(stored ?? -1) ? stored! : defaultSkipSeconds;
  }

  Future<void> setSkipSeconds(int seconds) =>
      _prefs.setInt(AppConstants.keySkipSeconds, seconds);

  /// Settings > Playback: the master switch for the no-picture verdict. Off
  /// by default, so a feed the check reads wrongly can be silenced for the
  /// whole app instead of channel by channel. The music exemption only
  /// applies while this is on.
  bool getDetectDeadFeeds() =>
      _prefs.getBool(AppConstants.keyDetectDeadFeeds) ?? false;
  Future<void> setDetectDeadFeeds(bool value) =>
      _prefs.setBool(AppConstants.keyDetectDeadFeeds, value);

  /// Settings > Playback: music and radio channels carry audio with nothing
  /// drawn, so they trip the no-picture check meant for dead feeds. On: those
  /// channels are never reported as having no picture. Off by default — a
  /// channel that never draws still counts as down until the viewer says its
  /// silence about pictures is the point.
  bool getTreatMusicAsPlaying() =>
      _prefs.getBool(AppConstants.keyTreatMusicAsPlaying) ?? false;
  Future<void> setTreatMusicAsPlaying(bool value) =>
      _prefs.setBool(AppConstants.keyTreatMusicAsPlaying, value);

  /// Settings > General: Home enters picture-in-picture while something
  /// plays. Off unless asked for; the in-app mini-player button still works.
  bool getPictureInPictureOnHome() =>
      _prefs.getBool(AppConstants.keyPictureInPictureOnHome) ?? false;
  Future<void> setPictureInPictureOnHome(bool value) =>
      _prefs.setBool(AppConstants.keyPictureInPictureOnHome, value);

  /// Saved per-series embedded subtitle preferences; legacy values are preserved.
  String? getSeriesSubtitlesJson() =>
      _prefs.getString(AppConstants.keySeriesSubtitles);
  Future<void> setSeriesSubtitlesJson(String json) =>
      _prefs.setString(AppConstants.keySeriesSubtitles, json);

  /// Public supplementary feeds are opt-in for new installs. Existing
  /// assignments continue to update until the user chooses their sources.
  Set<String>? getSupplementaryGuideSelection() =>
      _prefs.getStringList('iptv_supplementary_guides')?.toSet();
  Future<void> setSupplementaryGuideSelection(Set<String> ids) =>
      _prefs.setStringList('iptv_supplementary_guides', ids.toList()..sort());

  List<CustomGuideSource> getCustomGuideSources() {
    final raw = _prefs.getString('iptv_custom_guides');
    if (raw == null) return const [];
    try {
      final values = jsonDecode(raw);
      if (values is! List) return const [];
      return values
          .map(CustomGuideSource.fromJson)
          .whereType<CustomGuideSource>()
          .toList();
    } on FormatException {
      return const [];
    }
  }

  Future<void> setCustomGuideSources(List<CustomGuideSource> sources) async {
    final saved = await _prefs.setString('iptv_custom_guides',
        jsonEncode(sources.map((s) => s.toJson()).toList()));
    if (!saved) throw StateError('Could not save guide sources');
  }

  DateTime? getGuideEnrichmentRefresh(String url) {
    final value = _prefs.getInt('guide_fill_refresh:$url');
    return value == null ? null : DateTime.fromMillisecondsSinceEpoch(value);
  }

  Future<void> setGuideEnrichmentRefresh(String url) => _prefs.setInt(
      'guide_fill_refresh:$url', DateTime.now().millisecondsSinceEpoch);

  Set<String> getGuideEnrichmentRequestedIds(String url) =>
      (_prefs.getStringList('guide_fill_ids:$url') ?? const <String>[]).toSet();
  Future<void> setGuideEnrichmentRequestedIds(String url, Set<String> ids) =>
      _prefs.setStringList('guide_fill_ids:$url', ids.toList());
  Future<void> clearGuideEnrichmentRefreshes() async {
    for (final key in _prefs
        .getKeys()
        .where((k) =>
            k.startsWith('guide_fill_refresh:') ||
            k.startsWith('guide_fill_ids:'))
        .toList()) {
      await _prefs.remove(key);
    }
  }

  bool getLiveCategoryFolders() =>
      _prefs.getBool(_vk('live_category_folders')) ?? true;
  Future<void> setLiveCategoryFolders(bool enabled) =>
      _prefs.setBool(_vk('live_category_folders'), enabled);
  // "Merge and Organize Playlists" (Settings > Playlists & guide): one
  // USA/Sports/Movies row across playlists instead of one set each. Opt-in:
  // off until asked, because a viewer who never chose it must keep seeing
  // what each provider actually carries.
  bool getMergePlaylists() =>
      _prefs.getBool(_vk('merge_playlists')) ?? false;
  Future<void> setMergePlaylists(bool enabled) =>
      _prefs.setBool(_vk('merge_playlists'), enabled);
  /// Viewer-chosen folder for a category that StreamSports' own rules leave
  /// where it is, keyed by `categoryFolderKey(title)` and valued with a
  /// folder path such as `Sports` or `Entertainment / Movies`. Device-wide,
  /// not per playlist: a folded category is a property of the label, and a
  /// merged column has no single playlist to store it under.
  Map<String, String> getCategoryFolders() {
    final raw = _prefs.getString(_vk('category_folders'));
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on FormatException {
      return const {};
    }
  }

  Future<void> setCategoryFolders(Map<String, String> folders) =>
      _prefs.setString(_vk('category_folders'), jsonEncode(folders));
  Set<String> getOpenLiveCategoryFolders() =>
      (_prefs.getStringList(_vk('live_category_open')) ?? const <String>[])
          .toSet();
  Future<void> setOpenLiveCategoryFolders(Set<String> keys) =>
      _prefs.setStringList(_vk('live_category_open'), keys.toList());

  bool getTime24h() => _prefs.getBool(AppConstants.keyTime24h) ?? true;
  Future<void> setTime24h(bool value) =>
      _prefs.setBool(AppConstants.keyTime24h, value);

  bool getShowClock() => _prefs.getBool(AppConstants.keyShowClock) ?? true;
  Future<void> setShowClock(bool value) =>
      _prefs.setBool(AppConstants.keyShowClock, value);

  /// "Don't show this again" on the Multiview connections tip.
  bool getMultiviewHideTips() =>
      _prefs.getBool(AppConstants.keyMultiviewHideTips) ?? false;
  Future<void> setMultiviewHideTips(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewHideTips, value);

  /// Settings > General: open the last live channel fullscreen right after
  /// the splash (Android; Windows always does). Off = the "Hold > to resume"
  /// pill only.
  bool getResumeLastChannelAtStartup() =>
      _prefs.getBool(AppConstants.keyResumeLastChannelAtStartup) ?? true;
  Future<void> setResumeLastChannelAtStartup(bool value) =>
      _prefs.setBool(AppConstants.keyResumeLastChannelAtStartup, value);
  bool getResumeLastChannelInGuide() =>
      _prefs.getBool(AppConstants.keyResumeLastChannelInGuide) ?? false;
  Future<void> setResumeLastChannelInGuide(bool value) =>
      _prefs.setBool(AppConstants.keyResumeLastChannelInGuide, value);
  bool getHideMoviesShows() =>
      _prefs.getBool(AppConstants.keyHideMoviesShows) ?? false;
  Future<void> setHideMoviesShows(bool value) =>
      _prefs.setBool(AppConstants.keyHideMoviesShows, value);

  /// Separate Movies / TV Shows switches; unset = the old combined one.
  bool getHideMovies() =>
      _prefs.getBool(AppConstants.keyHideMovies) ?? getHideMoviesShows();
  Future<void> setHideMovies(bool value) =>
      _prefs.setBool(AppConstants.keyHideMovies, value);
  bool getHideShows() =>
      _prefs.getBool(AppConstants.keyHideShows) ?? getHideMoviesShows();
  Future<void> setHideShows(bool value) =>
      _prefs.setBool(AppConstants.keyHideShows, value);
  bool getVideoFill() => _prefs.getBool(AppConstants.keyVideoFill) ?? false;
  Future<void> setVideoFill(bool value) =>
      _prefs.setBool(AppConstants.keyVideoFill, value);

  bool getHideMultiview() =>
      _prefs.getBool(AppConstants.keyHideMultiview) ?? false;
  Future<void> setHideMultiview(bool value) =>
      _prefs.setBool(AppConstants.keyHideMultiview, value);

  /// Settings > Sports: hide the Sports entry. The hub's leagues, teams and
  /// channel picks are kept, so turning it back on restores the same board.
  bool getHideSports() => _prefs.getBool(AppConstants.keyHideSports) ?? false;
  Future<void> setHideSports(bool value) =>
      _prefs.setBool(AppConstants.keyHideSports, value);

  /// Settings > Your TV > Channel links: fall over to a linked backup after
  /// the channel stalls twice in ten minutes. Off by default.
  bool getAutoFailoverBuffering() =>
      _prefs.getBool(AppConstants.keyAutoFailoverBuffering) ?? false;
  Future<void> setAutoFailoverBuffering(bool value) =>
      _prefs.setBool(AppConstants.keyAutoFailoverBuffering, value);

  /// Settings > General: the "Hold > to resume" reminder pill (Android and
  /// Windows). Off hides only the pill; hold-Right still resumes.
  bool getShowResumePill() =>
      _prefs.getBool(AppConstants.keyShowResumePill) ?? true;
  Future<void> setShowResumePill(bool value) =>
      _prefs.setBool(AppConstants.keyShowResumePill, value);

  /// Favorite league ids in display order, using the original enabled-league
  /// preference key; null = never chosen (the
  /// screen falls back to its own default set).
  List<String>? getSportsLeagues() =>
      _prefs.getStringList(_vk(AppConstants.keySportsLeagues));
  Future<void> setSportsLeagues(List<String> ids) async {
    await _prefs.setStringList(_vk(AppConstants.keySportsLeagues), ids);
    await setSportsAllLeagues(false);
  }

  /// One profile-scoped write keeps the last browsing context consistent.
  List<String> getSportsBrowseSelection() =>
      _prefs.getStringList(_vk('sports_browse_selection')) ?? const [];
  Future<void> setSportsBrowseSelection(String? sport, String? league) =>
      _prefs.setStringList(
          _vk('sports_browse_selection'), [sport ?? '', league ?? '']);

  List<String> getSportsEventsSelection() =>
      _prefs.getStringList(_vk('sports_events_selection')) ?? const [];
  Future<void> setSportsEventsSelection(
          String? sport, String? league, String filter) =>
      _prefs.setStringList(_vk('sports_events_selection'),
          [sport ?? '', league ?? '', filter]);

  bool getSportsAllLeagues() =>
      _prefs.getBool(_vk('sports_all_leagues')) ?? false;
  Future<void> setSportsAllLeagues(bool value) =>
      _prefs.setBool(_vk('sports_all_leagues'), value);

  /// Separate opt-outs let newly discovered guide leagues appear on upgrades
  /// without rewriting a viewer's scoreboard selections.
  List<String> getHiddenGuideLeagues() =>
      _prefs.getStringList(_vk('sports_hidden_guide_leagues')) ?? const [];
  Future<void> setHiddenGuideLeagues(List<String> ids) =>
      _prefs.setStringList(_vk('sports_hidden_guide_leagues'), ids);

  /// Legacy catalogue additions, retained for preference migration. Enabled
  /// league IDs now determine selection without a separate add step.
  List<String> getSportsAddedLeagues() =>
      _prefs.getStringList(_vk(AppConstants.keySportsAddedLeagues)) ?? const [];
  Future<void> setSportsAddedLeagues(List<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keySportsAddedLeagues), ids);

  /// The opening league id (null = none), using the legacy favorite key. See
  /// [AppConstants.keySportsFavoriteLeague].
  String? getSportsFavoriteLeague() =>
      _prefs.getString(_vk(AppConstants.keySportsFavoriteLeague));
  Future<void> setSportsFavoriteLeague(String? id) => id == null
      ? _prefs.remove(_vk(AppConstants.keySportsFavoriteLeague))
      : _prefs.setString(_vk(AppConstants.keySportsFavoriteLeague), id);

  String getSportsChannelFilter() =>
      _prefs.getString(_vk('sports_channel_filter')) ?? 'possible';
  Future<void> setSportsChannelFilter(String value) =>
      _prefs.setString(_vk('sports_channel_filter'), value);

  /// "When" filter on the Sports tab (`SportsTimeFilter.name`); null until the
  /// viewer picks one, so the screen keeps its own default.
  String? getSportsTimeFilter() =>
      _prefs.getString(_vk(AppConstants.keySportsTimeFilter));
  Future<void> setSportsTimeFilter(String value) =>
      _prefs.setString(_vk(AppConstants.keySportsTimeFilter), value);

  bool getSportsWithChannel() =>
      _prefs.getBool(_vk(AppConstants.keySportsWithChannel)) ?? false;
  Future<void> setSportsWithChannel(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsWithChannel), value);

  bool getSportsOnlineExtras() =>
      _prefs.getBool(_vk('sports_online_extras')) ?? true;
  Future<void> setSportsOnlineExtras(bool enabled) =>
      _prefs.setBool(_vk('sports_online_extras'), enabled);

  bool getSportsHideScores() =>
      _prefs.getBool(_vk(AppConstants.keySportsHideScores)) ?? false;
  Future<void> setSportsHideScores(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsHideScores), value);

  bool getSportsHideMyTeamsScores() =>
      _prefs.getBool(_vk(AppConstants.keySportsHideMyTeamsScores)) ?? false;
  Future<void> setSportsHideMyTeamsScores(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsHideMyTeamsScores), value);

  String? getSportsScoresScope() =>
      _prefs.getString(_vk(AppConstants.keySportsScoresScope));
  Future<void> setSportsScoresScope(String value) =>
      _prefs.setString(_vk(AppConstants.keySportsScoresScope), value);

  /// Sports options: show the betting line on game cards (on by default).
  bool getSportsShowOdds() =>
      _prefs.getBool(_vk(AppConstants.keySportsShowOdds)) ?? true;
  Future<void> setSportsShowOdds(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsShowOdds), value);

  /// Sports options: show the in-app kickoff banner for followed teams
  /// (on by default). In-app only: no notification permission or background
  /// work is involved.
  bool getSportsKickoffReminders() =>
      _prefs.getBool(_vk(AppConstants.keySportsKickoffReminders)) ?? true;
  Future<void> setSportsKickoffReminders(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsKickoffReminders), value);

  static const sportsCardSizes = {'small', 'standard', 'large'};

  /// Sports options: 'small', 'standard' (default) or 'large'.
  String getSportsCardSize() {
    final stored = _prefs.getString(_vk(AppConstants.keySportsCardSize));
    return stored != null && sportsCardSizes.contains(stored)
        ? stored
        : 'standard';
  }

  Future<void> setSportsCardSize(String value) =>
      _prefs.setString(_vk(AppConstants.keySportsCardSize), value);

  /// Sports options: playlist id to match first, or null for the browsed
  /// playlist.
  String? getSportsPreferredPlaylistId() {
    final stored =
        _prefs.getString(_vk(AppConstants.keySportsPreferredPlaylist));
    return stored == null || stored.isEmpty ? null : stored;
  }

  Future<void> setSportsPreferredPlaylistId(String? id) => id == null
      ? _prefs.remove(_vk(AppConstants.keySportsPreferredPlaylist))
      : _prefs.setString(_vk(AppConstants.keySportsPreferredPlaylist), id);

  /// Raw JSON of the user's game/team -> channel picks; parsed by
  /// `SportsChannelPicks` (null = none yet).
  String? getSportsChannelPicks() =>
      _prefs.getString(_vk(AppConstants.keySportsChannelPicks));
  Future<void> setSportsChannelPicks(String json) =>
      _prefs.setString(_vk(AppConstants.keySportsChannelPicks), json);

  /// Completed per-day Sports Hub channel mapping, shared by household sync.
  String? getSportsBoardMap() =>
      _prefs.getString(_vk(AppConstants.keySportsBoardMap));
  Future<void> setSportsBoardMap(String json) =>
      _prefs.setString(_vk(AppConstants.keySportsBoardMap), json);

  /// My Teams, in follow order, as `leagueId|teamId` (parsed by
  /// `FollowedTeam.parse`).
  List<String> getSportsFollowedTeams() =>
      _prefs.getStringList(_vk(AppConstants.keySportsFollowedTeams)) ??
      const [];
  Future<void> setSportsFollowedTeams(List<String> teams) =>
      _prefs.setStringList(_vk(AppConstants.keySportsFollowedTeams), teams);

  Map<String, String> getSportsTeamNames() =>
      _sportsTeamStrings('sports_team_names');
  Map<String, String> getSportsTeamLogos() =>
      _sportsTeamStrings('sports_team_logos');
  Map<String, String> _sportsTeamStrings(String key) {
    try {
      return Map<String, String>.from(
          jsonDecode(_prefs.getString(_vk(key)) ?? '{}') as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> setSportsTeamNames(Map<String, String> names) =>
      _prefs.setString(_vk('sports_team_names'), jsonEncode(names));

  /// Adds [names] to the stored team names, keeping every other entry.
  ///
  /// Sports follows and the Team mapping screen both write this map, and each
  /// holds only the teams it has seen. Replacing it meant one writer's save
  /// dropped the other's entries, which put raw team ids back in the mapping
  /// screen's saved list.
  Future<void> mergeSportsTeamNames(Map<String, String> names) async {
    if (names.isEmpty) return;
    await setSportsTeamNames({...getSportsTeamNames(), ...names});
  }

  Future<void> setSportsTeamLogos(Map<String, String> logos) =>
      _prefs.setString(_vk('sports_team_logos'), jsonEncode(logos));

  /// Adds [logos] to the stored team logos, keeping every other entry; see
  /// [mergeSportsTeamNames].
  Future<void> mergeSportsTeamLogos(Map<String, String> logos) async {
    if (logos.isEmpty) return;
    await setSportsTeamLogos({...getSportsTeamLogos(), ...logos});
  }

  /// Forgets one team's name and logo. The screens merge into these maps, so an
  /// unfollow needs this one deliberate delete rather than a smaller map to
  /// write.
  Future<void> removeSportsTeamIdentity(String key) async {
    await setSportsTeamNames(getSportsTeamNames()..remove(key));
    await setSportsTeamLogos(getSportsTeamLogos()..remove(key));
  }

  /// Last Multiview layout: true = 4 screens (2x2), false = 2 stacked.
  bool getMultiviewQuad() =>
      _prefs.getBool(AppConstants.keyMultiviewQuad) ?? false;
  Future<void> setMultiviewQuad(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewQuad, value);

  /// Falls back to the first entry (Minimalist) when unset or when the
  /// stored id doesn't match a known palette — no migration attempted from
  /// the old single-seed-color storage, a fresh sensible default is simpler
  /// than trying to map an arbitrary old color onto the closest palette.
  String getPaletteId() =>
      _prefs.getString(AppConstants.keyPaletteId) ??
      AppConstants.cyberpunkPalettes.first.id;
  Future<void> setPaletteId(String id) =>
      _prefs.setString(AppConstants.keyPaletteId, id);

  /// 'classic' when unset or unknown — the look every existing install and
  /// geometry test was built against.
  String getSurfaceStyleId() =>
      _prefs.getString(AppConstants.keySurfaceStyle) ?? 'classic';
  Future<void> setSurfaceStyleId(String id) =>
      _prefs.setString(AppConstants.keySurfaceStyle, id);

  /// 'auto' or 'tv'. A saved 'phone' (the old phone-only home screen,
  /// removed) reads as 'auto'.
  String getLayoutMode() {
    final mode = _prefs.getString(AppConstants.keyLayoutMode) ??
        AppConstants.defaultLayoutMode;
    return mode == 'phone' ? 'auto' : mode;
  }

  Future<void> setLayoutMode(String mode) =>
      _prefs.setString(AppConstants.keyLayoutMode, mode);

  /// 'auto' or a language code ('en', 'fr', 'es', 'it'). main.dart reads the key directly before `runApp`
  /// (the splash text is already translated).
  String getLanguage() =>
      _prefs.getString(AppConstants.keyLanguage) ?? 'auto';
  Future<void> setLanguage(String value) =>
      _prefs.setString(AppConstants.keyLanguage, value);

  /// 'live' or 'timeline'.
  String getGuideViewMode() =>
      _prefs.getString(AppConstants.keyGuideViewMode) ??
      AppConstants.defaultGuideViewMode;
  Future<void> setGuideViewMode(String mode) =>
      _prefs.setString(AppConstants.keyGuideViewMode, mode);

  bool getGuideFullVideo() =>
      _prefs.getBool(AppConstants.keyGuideFullVideo) ?? false;
  Future<void> setGuideFullVideo(bool value) =>
      _prefs.setBool(AppConstants.keyGuideFullVideo, value);

  // --- Favorites (per viewer, shared across every playlist) -----------------
  // Favorites aren't namespaced by playlist (a favorited channel is just a
  // composite playlistId::rawId already, so there's no collision risk the
  // way group *names* have) but ARE namespaced per viewer — see
  // "Viewer-profile scoping" below.

  Set<String> getFavorites() =>
      (_prefs.getStringList(_vk(AppConstants.keyFavorites)) ?? []).toSet();
  Future<void> setFavorites(Set<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyFavorites), ids.toList());

  Set<String> getFavoriteSeries() =>
      (_prefs.getStringList(_vk(AppConstants.keyFavoriteSeries)) ?? []).toSet();
  Future<void> setFavoriteSeries(Set<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyFavoriteSeries), ids.toList());

  // --- Hidden / favorited groups (per playlist, per viewer) -----------------
  // Group identity is (playlistId, title), not just title — two different
  // providers can easily have a same-named category. Each playlist gets its
  // own namespaced key rather than one shared Set, so there's no collision;
  // each viewer gets its own copy of that on top, so a restricted viewer's
  // hidden groups are independent of what any other viewer hides.

  Set<String> getHiddenGroups(String playlistId) =>
      (_prefs.getStringList(_vkp(AppConstants.keyHiddenGroups, playlistId)) ??
              [])
          .toSet();
  Future<void> setHiddenGroups(String playlistId, Set<String> groups) =>
      _prefs.setStringList(
          _vkp(AppConstants.keyHiddenGroups, playlistId), groups.toList());

  /// Independent content scopes inherit old visibility until the first scoped edit.
  /// Write all three scopes together so changing Live TV cannot change a same-named
  /// Movies or Series category after restart.
  Set<String> getHiddenGroupsForType(String playlistId, String type) {
    final raw = _prefs.getString(_vkp('hidden_groups_by_type', playlistId));
    if (raw != null) {
      try {
        final value = (jsonDecode(raw) as Map)[type];
        if (value is List) return value.whereType<String>().toSet();
      } catch (_) {
        /* Retain the legacy selection if saved data is malformed. */
      }
    }
    return getHiddenGroups(playlistId);
  }

  Future<void> setHiddenGroupsForType(
      String playlistId, String type, Set<String> groups) {
    final scopes = {
      for (final key in ['tv', 'vod', 'series'])
        key: getHiddenGroupsForType(playlistId, key).toList()
    };
    scopes[type] = groups.toList();
    return _prefs.setString(
        _vkp('hidden_groups_by_type', playlistId), jsonEncode(scopes));
  }

  /// Keyed by `Channel.rawId` (not the composite `id`) — this is already
  /// namespaced per playlist and per viewer via the key suffixes, same as
  /// [getHiddenGroups].
  Set<String> getHiddenChannels(String playlistId) =>
      (_prefs.getStringList(_vkp(AppConstants.keyHiddenChannels, playlistId)) ??
              [])
          .toSet();
  Future<void> setHiddenChannels(String playlistId, Set<String> rawIds) =>
      _prefs.setStringList(
          _vkp(AppConstants.keyHiddenChannels, playlistId), rawIds.toList());

  /// Keyed by `Channel.rawId` -> the assigned EPG feed's own channel id —
  /// see [AppConstants.keyEpgIdOverrides]'s doc comment. A malformed/
  /// pre-Map value (there isn't one pre-existing, but a corrupt prefs
  /// entry isn't unheard of elsewhere in this file) reads back as empty
  /// rather than throwing.
  Map<String, String> getEpgIdOverrides(String playlistId) {
    final raw =
        _prefs.getString('${AppConstants.keyEpgIdOverrides}_$playlistId');
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>)
          .map((k, v) => MapEntry(k, v as String));
    } catch (_) {
      return {};
    }
  }

  Future<void> setEpgIdOverrides(
          String playlistId, Map<String, String> overrides) =>
      _prefs.setString('${AppConstants.keyEpgIdOverrides}_$playlistId',
          jsonEncode(overrides));

  /// Keyed by `Channel.rawId` -> the linked channel's own (playlistId,
  /// rawId) — see [AppConstants.keyChannelLinks]'s doc comment. Same
  /// "corrupt/missing reads back empty" tolerance as [getEpgIdOverrides].
  Map<String, ChannelLink> getChannelLinks(String playlistId) {
    final raw = _prefs.getString('${AppConstants.keyChannelLinks}_$playlistId');
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) {
        final m = v as Map<String, dynamic>;
        return MapEntry(k, (
          playlistId: m['playlistId'] as String,
          rawId: m['rawId'] as String
        ));
      });
    } catch (_) {
      return {};
    }
  }

  Future<void> setChannelLinks(
          String playlistId, Map<String, ChannelLink> links) =>
      _prefs.setString(
          '${AppConstants.keyChannelLinks}_$playlistId',
          jsonEncode(links.map((k, v) =>
              MapEntry(k, {'playlistId': v.playlistId, 'rawId': v.rawId}))));

  /// Channel stations, one device-wide blob — see [AppConstants.keyStations]
  /// for why this is not namespaced per playlist or per viewer. A blob that
  /// fails to decode, or an entry that is not a station, reads back as nothing
  /// rather than throwing: this is stored data the viewer never typed.
  List<Station> getStations() {
    final raw = _prefs.getString(AppConstants.keyStations);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final stations = <Station>[];
      for (final entry in decoded) {
        final station = Station.fromJson(entry);
        if (station != null) stations.add(station);
      }
      return stations;
    } catch (_) {
      return const [];
    }
  }

  Future<void> setStations(List<Station> stations) => _prefs.setString(
      AppConstants.keyStations,
      jsonEncode([for (final station in stations) station.toJson()]));

  /// The viewer's display names for one playlist (`rawId` -> name). Empty
  /// when nothing is renamed; a corrupt blob reads back empty.
  Map<String, String> getChannelNames(String playlistId) {
    final raw = _prefs.getString('${AppConstants.keyChannelNames}_$playlistId');
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final e in decoded.entries)
          if (e.key.isNotEmpty &&
              e.value is String &&
              (e.value as String).isNotEmpty)
            e.key: e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> setChannelNames(
          String playlistId, Map<String, String> names) =>
      _prefs.setString(
          '${AppConstants.keyChannelNames}_$playlistId', jsonEncode(names));

  /// The viewer's own clean-up words — see
  /// [AppConstants.keyChannelCleanupWords]. Empty by default.
  List<String> getChannelCleanupWords() =>
      (_prefs.getStringList(AppConstants.keyChannelCleanupWords) ?? const [])
          .map((word) => word.trim())
          .where((word) => word.isNotEmpty)
          .toList();

  Future<void> setChannelCleanupWords(List<String> words) => _prefs
      .setStringList(AppConstants.keyChannelCleanupWords, words);

  /// See [AppConstants.keyAutoPairedChannelLinks]'s doc comment.
  Set<String> getAutoPairedChannelLinks(String playlistId) =>
      (_prefs.getStringList(
                  '${AppConstants.keyAutoPairedChannelLinks}_$playlistId') ??
              [])
          .toSet();
  Future<void> setAutoPairedChannelLinks(
          String playlistId, Set<String> rawIds) =>
      _prefs.setStringList(
          '${AppConstants.keyAutoPairedChannelLinks}_$playlistId',
          rawIds.toList());

  /// See [AppConstants.keyAutoPairedEpgOverrides]'s doc comment.
  Set<String> getAutoPairedEpgOverrides(String playlistId) =>
      (_prefs.getStringList(
                  '${AppConstants.keyAutoPairedEpgOverrides}_$playlistId') ??
              [])
          .toSet();
  Future<void> setAutoPairedEpgOverrides(
          String playlistId, Set<String> rawIds) =>
      _prefs.setStringList(
          '${AppConstants.keyAutoPairedEpgOverrides}_$playlistId',
          rawIds.toList());

  Set<String> getFavoritedGroups(String playlistId) => (_prefs.getStringList(
              _vkp(AppConstants.keyFavoritedGroups, playlistId)) ??
          [])
      .toSet();
  Future<void> setFavoritedGroups(String playlistId, Set<String> groups) =>
      _prefs.setStringList(
          _vkp(AppConstants.keyFavoritedGroups, playlistId), groups.toList());

  /// [type] is 'tv'/'vod'/'series' — see [AppConstants.keyGroupOrder].
  /// Empty = provider order (nothing moved yet).
  List<String> getGroupOrder(String playlistId, String type) =>
      _prefs.getStringList(
          _vkp('${AppConstants.keyGroupOrder}_$type', playlistId)) ??
      [];
  Future<void> setGroupOrder(
          String playlistId, String type, List<String> titles) =>
      _prefs.setStringList(
          _vkp('${AppConstants.keyGroupOrder}_$type', playlistId), titles);

  // --- Search history (per viewer) ------------------------------------------

  static const _maxRecentSearches = 10;

  /// Most-recent-first. Shared across Live TV/Movies/TV Shows scopes rather
  /// than kept separate per scope — simpler, and a remembered search is
  /// useful regardless of which scope tab happens to be selected right now.
  List<String> getRecentSearches() =>
      _prefs.getStringList(_vk(AppConstants.keyRecentSearches)) ?? [];

  Future<void> addRecentSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return Future.value();
    final list = getRecentSearches()
        .where((s) => s.toLowerCase() != trimmed.toLowerCase())
        .toList();
    list.insert(0, trimmed);
    if (list.length > _maxRecentSearches) {
      list.removeRange(_maxRecentSearches, list.length);
    }
    return _prefs.setStringList(_vk(AppConstants.keyRecentSearches), list);
  }

  Future<void> clearRecentSearches() =>
      _prefs.remove(_vk(AppConstants.keyRecentSearches));

  // --- EPG cache -------------------------------------------------------------
  // The program data itself lives in `EpgDatabase`. Only the last-updated
  // timestamp stays here.

  DateTime? getEpgLastUpdated() {
    final raw = _prefs.getString(AppConstants.keyEpgLastUpdated);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setEpgLastUpdated(DateTime time) =>
      _prefs.setString(AppConstants.keyEpgLastUpdated, time.toIso8601String());

  // --- Full catalog sync (per playlist) -----------------------------------
  // Sync frequency itself lives directly on PlaylistProfile.syncFrequencyHours
  // now (see StorageService.setPlaylists) — only the "when did it last
  // actually run" timestamp needs its own namespaced key here.

  DateTime? getLastFullSyncAt(String playlistId) {
    final raw =
        _prefs.getString('${AppConstants.keyLastFullSyncAt}_$playlistId');
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setLastFullSyncAt(String playlistId, DateTime time) =>
      _prefs.setString('${AppConstants.keyLastFullSyncAt}_$playlistId',
          time.toIso8601String());

  // --- Change probe (per playlist) ----------------------------------------
  // The shortest scheduled window in the app. These only record *when* the
  // provider was last asked whether it changed, so frequent checkpoints cost a
  // prefs read rather than a request.

  DateTime? getLastContentCheck(String playlistId) {
    final raw =
        _prefs.getString('${AppConstants.keyLastContentCheck}_$playlistId');
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setLastContentCheck(String playlistId, DateTime time) =>
      _prefs.setString('${AppConstants.keyLastContentCheck}_$playlistId',
          time.toIso8601String());

  /// What the provider served when the playlist was last downloaded, as
  /// `PlaylistSession.contentFingerprint` reports it. Absent means unknown —
  /// an install from before the probe existed, or a playlist just added — and
  /// the probe records one instead of treating that as a change.
  String? getContentSignature(String playlistId) =>
      _prefs.getString('${AppConstants.keyContentSignature}_$playlistId');

  Future<void> setContentSignature(String playlistId, String signature) =>
      _prefs.setString(
          '${AppConstants.keyContentSignature}_$playlistId', signature);

  /// When the mid-session tick last fetched this playlist's channels. Absent
  /// means never, which the tick treats as due.
  DateTime? getLastLiveRefreshAt(String playlistId) {
    final raw = _prefs
        .getString('${AppConstants.keyLastLiveRefresh}_$playlistId');
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setLastLiveRefreshAt(String playlistId, DateTime time) =>
      _prefs.setString('${AppConstants.keyLastLiveRefresh}_$playlistId',
          time.toIso8601String());

  // --- Resume playback (per viewer) ---------------------------------------

  String? getLastChannelId() =>
      _prefs.getString(_vk(AppConstants.keyLastChannelId));
  Future<void> setLastChannelId(String id) =>
      _prefs.setString(_vk(AppConstants.keyLastChannelId), id);

  /// The viewer suffix goes at the *end*, after [channelId] — not
  /// immediately after the prefix — so every viewer's position/duration key
  /// still starts with [AppConstants.keyLastPositionPrefix]/
  /// [keyLastDurationPrefix] and [clearCache]'s existing `startsWith` sweep
  /// below keeps catching all of them, not just Main's.
  String _positionKey(String channelId) =>
      _vk('${AppConstants.keyLastPositionPrefix}$channelId');
  String _durationKey(String channelId) =>
      _vk('${AppConstants.keyLastDurationPrefix}$channelId');

  int getLastPosition(String channelId) =>
      _prefs.getInt(_positionKey(channelId)) ?? 0;
  Future<void> setLastPosition(String channelId, int milliseconds) =>
      _prefs.setInt(_positionKey(channelId), milliseconds);

  int getLastDuration(String channelId) =>
      _prefs.getInt(_durationKey(channelId)) ?? 0;

  /// A resume point known only as a fraction (Trakt/Simkl paused at 42 %,
  /// the title never played here so its length is unknown): saved as
  /// position/duration on a 1,000,000 scale, so progress bars and "resume"
  /// read it as is, plus a flag so the player converts it to a real time
  /// once the duration is known ([PlaybackService.play]). Its key starts
  /// with the position prefix, so clearing history sweeps it too.
  static const resumeFractionScale = 1000000;
  String _fractionKey(String channelId) =>
      _vk('${AppConstants.keyLastPositionPrefix}frac:$channelId');

  Future<void> setResumeFraction(String channelId, double fraction) async {
    await _prefs.setBool(_fractionKey(channelId), true);
    await setLastDuration(channelId, resumeFractionScale);
    await setLastPosition(
        channelId, (fraction.clamp(0.0, 1.0) * resumeFractionScale).round());
  }

  bool isResumeFraction(String channelId) =>
      _prefs.getBool(_fractionKey(channelId)) ?? false;

  Future<void> clearResumeFraction(String channelId) =>
      _prefs.remove(_fractionKey(channelId));
  Future<void> setLastDuration(String channelId, int milliseconds) =>
      _prefs.setInt(_durationKey(channelId), milliseconds);

  /// Fraction watched (0.0-1.0), or null when there's nothing to compute
  /// one from — no saved position, or duration was never recorded (e.g.
  /// playback never got far enough to report one).
  double? getWatchedFraction(String channelId) {
    final duration = getLastDuration(channelId);
    final position = getLastPosition(channelId);
    if (duration <= 0 || position <= 0) return null;
    return (position / duration).clamp(0.0, 1.0);
  }

  /// True once far enough into playback to call it done — not exactly 100%,
  /// since end credits/a few trailing seconds are routinely never watched.
  bool isFullyWatched(String channelId) {
    final fraction = getWatchedFraction(channelId);
    return fraction != null && fraction >= 0.95;
  }

  /// The active viewer's saved positions/durations — the movie/episode
  /// progress bars and Continue Watching resume points (Settings > General
  /// "Clear Movies & TV Shows history"). Other viewers' keys are untouched:
  /// Main's are the bare keys (no viewer suffix), everyone else's end with
  /// their own suffix (see [_vk]).
  Future<void> clearPlaybackPositions() async {
    final ownSuffix = '${AppConstants.viewerKeySuffix}$_activeViewerId';
    final isMain = _activeViewerId == AppConstants.mainViewerId;
    final keys = _prefs
        .getKeys()
        .where((k) =>
            (k.startsWith(AppConstants.keyLastPositionPrefix) ||
                k.startsWith(AppConstants.keyLastDurationPrefix)) &&
            (isMain
                ? !k.contains(AppConstants.viewerKeySuffix)
                : k.endsWith(ownSuffix)))
        .toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }

  /// Clears EPG cache, the entire on-disk playlist/catalog cache (including
  /// the per-category files — there's one per VOD/series category, named
  /// dynamically by category id, so wiping the whole directory is simpler
  /// and more thorough than trying to enumerate them), and saved playback
  /// positions. Playlist/EPG source settings, favorites, and hidden-group
  /// choices are left untouched.
  // --- Device transfer (Settings > Transfer to another device) -----------

  /// The pending internet transfer's raw JSON (`AppConstants.keyCloudTransfer`).
  Future<void> clearCache() async {
    await _prefs.remove(AppConstants.keyEpgCache);
    await _prefs.remove(AppConstants.keyEpgLastUpdated);
    await _prefs.remove(AppConstants.keyLastFullSyncAt);
    final positionKeys = _prefs
        .getKeys()
        .where((k) =>
            k.startsWith(AppConstants.keyLastPositionPrefix) ||
            k.startsWith(AppConstants.keyLastDurationPrefix) ||
            k.startsWith('${AppConstants.keyLastFullSyncAt}_'))
        .toList();
    for (final key in positionKeys) {
      await _prefs.remove(key);
    }

    final dir = await _ensureCacheDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);
  }

  // --- Viewer-profile scoping ----------------------------------------------
  // See `AppConstants`' "Viewer profiles" section and `ViewerProfile`'s doc
  // comment for the feature. Every getter/setter above this point that's
  // marked "(per viewer)" below resolves its key through `_vk`/`_vkp`
  // instead of the bare constant — a no-op for `mainViewerId`, so an
  // upgrading install with no other viewer keeps reading/writing exactly
  // the key it always has.

  /// Appends the active viewer's suffix to [base] — a no-op for
  /// [AppConstants.mainViewerId]. Every per-viewer getter/setter is built
  /// from this (or [_vkp] for a key that's also namespaced per playlist).
  String _vk(String base) => _activeViewerId == AppConstants.mainViewerId
      ? base
      : '$base${AppConstants.viewerKeySuffix}$_activeViewerId';

  /// Same as [_vk], for a key namespaced per playlist *and* per viewer —
  /// the playlist suffix always comes first, viewer suffix last, so
  /// `deleteViewerData`'s single "ends with the viewer suffix" sweep still
  /// finds it regardless of which playlist it belongs to.
  String _vkp(String base, String playlistId) => _vk('${base}_$playlistId');

  String getActiveViewerId() => _activeViewerId;

  Future<void> setActiveViewerId(String id) async {
    _activeViewerId = id;
    await _prefs.setString(AppConstants.keyActiveViewerId, id);
    await _migrateSportsCoverage();
  }

  bool getFavoritesDbReconciled() =>
      _prefs.getBool(AppConstants.keyFavoritesDbReconciled) ?? false;
  Future<void> setFavoritesDbReconciled(bool value) =>
      _prefs.setBool(AppConstants.keyFavoritesDbReconciled, value);

  /// Cloud sync bookkeeping (the secret, this TV's device id, the agreed
  /// snapshot cursor, the store's address). Read by `CloudSyncService`;
  /// everything but the address stays on this TV.
  String? getSyncSecret() => _prefs.getString(AppConstants.keySyncSecret);
  Future<void> setSyncSecret(String? value) async {
    if (value == null) {
      await _prefs.remove(AppConstants.keySyncSecret);
    } else {
      await _prefs.setString(AppConstants.keySyncSecret, value);
    }
  }

  String? getSyncDevice() => _prefs.getString(AppConstants.keySyncDevice);
  Future<void> setSyncDevice(String value) =>
      _prefs.setString(AppConstants.keySyncDevice, value);

  /// What this device published as its name. Local only: the copy other devices
  /// read lives in the store, sealed.
  String? getSyncDeviceName() => _prefs.getString(AppConstants.keySyncDeviceName);
  Future<void> setSyncDeviceName(String value) =>
      _prefs.setString(AppConstants.keySyncDeviceName, value);

  String? getSyncCursor() => _prefs.getString(AppConstants.keySyncCursor);
  Future<void> setSyncCursor(String value) =>
      _prefs.setString(AppConstants.keySyncCursor, value);

  /// The hosted relay unless this TV was pointed elsewhere. Never empty:
  /// an unset key falls back to [AppConstants.defaultSyncServer] so a fresh
  /// install can Create/Join without typing an address first.
  ///
  /// A retired default that a TV saved while it was current reads as unset
  /// too: that host is gone, so keeping it would leave the TV on a dead
  /// address with no way back but the address field.
  String getSyncServer() {
    final stored = _prefs.getString(AppConstants.keySyncServer)?.trim();
    if (stored == null || stored.isEmpty) return AppConstants.defaultSyncServer;
    for (final retired in AppConstants.retiredSyncServers) {
      if (stored == retired || stored == '$retired/') {
        return AppConstants.defaultSyncServer;
      }
    }
    return stored;
  }
  Future<void> setSyncServer(String value) =>
      _prefs.setString(AppConstants.keySyncServer, value);

  /// Every stored preference, exactly as saved. The device-transfer bundle
  /// needs the raw values — re-reading 79 typed settings one getter at a time
  /// would silently drop any key added later.
  Map<String, Object?> rawPreferences() => {
        for (final key in _prefs.getKeys()) key: _prefs.get(key),
      };

  /// Remove [remove], then write [values] — a device transfer replaces this
  /// device's configuration rather than merging two sets of playlists.
  ///
  /// Returns false when [isCancelled] reports a timeout before the first
  /// change, leaving every preference untouched. Once a write starts the batch
  /// finishes, so a timeout cannot leave a half-applied configuration.
  ///
  /// The replacement is staged in one commit first and rolled back if a write
  /// fails; a process killed part-way is finished by [init] on the next
  /// launch, so the device lands on all-old or all-new, never a mix.
  Future<bool> replaceRawPreferences(
    Map<String, Object?> values, {
    required Iterable<String> remove,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return false;
    final normalized = <String, Object?>{};
    for (final entry in values.entries) {
      if (!_isValidPreferenceValue(entry.value)) {
        throw ArgumentError('Unsupported preference value for ${entry.key}');
      }
      final value = entry.value;
      normalized[entry.key] =
          value is List ? value.whereType<String>().toList() : value;
    }
    final removeList = remove.toList();
    final before = rawPreferences();
    await _prefs.setString(
      AppConstants.keyPendingReplace,
      jsonEncode({'values': normalized, 'remove': removeList}),
    );
    try {
      await _applyRawReplacement(
        normalized,
        removeList,
        onBeforeWrite: debugBeforeReplaceWrite,
      );
    } catch (_) {
      await _restoreRawPreferences(before);
      await _prefs.remove(AppConstants.keyPendingReplace);
      rethrow;
    }
    await _prefs.remove(AppConstants.keyPendingReplace);
    return true;
  }

  static bool _isValidPreferenceValue(Object? value) =>
      value is String ||
      value is bool ||
      value is int ||
      value is double ||
      (value is List && value.every((v) => v is String));

  Future<void> _completePendingReplace() async {
    final raw = _prefs.getString(AppConstants.keyPendingReplace);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        await _prefs.remove(AppConstants.keyPendingReplace);
        return;
      }
      final values = decoded['values'];
      final remove = decoded['remove'];
      if (values is! Map || remove is! List) {
        await _prefs.remove(AppConstants.keyPendingReplace);
        return;
      }
      final normalized = <String, Object?>{};
      var valid = true;
      for (final entry in values.entries) {
        final key = entry.key;
        if (key is! String || !_isValidPreferenceValue(entry.value)) {
          valid = false;
          break;
        }
        final value = entry.value;
        normalized[key] =
            value is List ? value.whereType<String>().toList() : value;
      }
      if (!valid) {
        await _prefs.remove(AppConstants.keyPendingReplace);
        return;
      }
      await _applyRawReplacement(normalized, remove.whereType<String>());
      await _prefs.remove(AppConstants.keyPendingReplace);
    } catch (e) {
      // Keep the marker so the next launch tries again; the app still starts
      // with whatever is stored now.
      debugPrint('StorageService: could not finish a pending configuration '
          'replace (${e.runtimeType}).');
    }
  }

  Future<void> _applyRawReplacement(
    Map<String, Object?> values,
    Iterable<String> remove, {
    void Function(String key, Object? value)? onBeforeWrite,
  }) async {
    for (final key in remove) {
      await _prefs.remove(key);
    }
    for (final entry in values.entries) {
      onBeforeWrite?.call(entry.key, entry.value);
      await _writePreference(entry.key, entry.value);
    }
  }

  Future<void> _writePreference(String key, Object? value) async {
    if (value is String) {
      await _prefs.setString(key, value);
    } else if (value is bool) {
      await _prefs.setBool(key, value);
    } else if (value is int) {
      await _prefs.setInt(key, value);
    } else if (value is double) {
      await _prefs.setDouble(key, value);
    } else if (value is List) {
      await _prefs.setStringList(key, value.whereType<String>().toList());
    } else {
      throw ArgumentError('Unsupported preference value for $key');
    }
  }

  Future<void> _restoreRawPreferences(Map<String, Object?> snapshot) async {
    try {
      for (final key in _prefs.getKeys().toList()) {
        if (!snapshot.containsKey(key)) await _prefs.remove(key);
      }
      for (final entry in snapshot.entries) {
        await _writePreference(entry.key, entry.value);
      }
    } catch (e) {
      debugPrint('StorageService: could not roll back a replaced '
          'configuration (${e.runtimeType}).');
    }
  }
}
