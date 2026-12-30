import '../utils/guide_enrichment.dart';
import '../utils/playlist_user_agent.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import '../models/channel.dart';
import '../models/m3u_group.dart';
import '../models/playlist_profile.dart';
import '../models/series_details.dart';
import '../models/station.dart';
import '../models/vod_details.dart';
import '../models/xtream_series.dart';
import '../utils/channel_name_matching.dart';
import '../utils/constants.dart';
import '../utils/live_category_folders.dart';
import '../utils/merged_categories.dart';
import '../utils/station_preference.dart';
import '../utils/station_rows.dart';
import '../utils/station_seeding.dart';
import '../utils/thai_epg.dart';
import 'catalog_database.dart';
import 'epg_service.dart';
import 'epg_database.dart' show EpgRow;
import 'm3u_parser.dart';
import 'playlist_session.dart';
import 'stalker_portal_service.dart';
import 'storage_service.dart';
import 'channel_names.dart';

/// The one channel in [candidates] that [source] should fail over to:
/// the other side of a provider backup pair — the same letters, digits and
/// `+` name core, with exactly one of the two carrying a trailing decoration
/// ("ESPN" beside "ESPN*"). Null when there is none or more than one, the
/// same "leave it for the manual picker" rule the cross-playlist match uses.
Channel? backupCopyInPlaylist(Channel source, List<Channel> candidates) {
  final sourceCore = channelNameCore(source.name);
  if (sourceCore.isEmpty) return null;
  final sourceIsBackup = hasTrailingNameMarker(source.name);
  Channel? found;
  for (final candidate in candidates) {
    if (candidate.playlistId == source.playlistId &&
        candidate.rawId == source.rawId) {
      continue;
    }
    if (channelNameCore(candidate.name) != sourceCore) continue;
    if (hasTrailingNameMarker(candidate.name) == sourceIsBackup) continue;
    if (found != null) return null;
    found = candidate;
  }
  return found;
}

/// The links one Auto-Pair pass would add for the channels of a single
/// playlist — the pure rule behind [PlaylistManager.autoPairChannelLinks],
/// kept separate so it can be tested without loaded sessions.
///
/// A channel is first matched by [canonicalChannelKey] against every other
/// playlist. It must be found in exactly one of them, exactly once — that
/// unambiguous exact match is what makes cross-playlist pairing safe, and
/// anything else is left to the manual picker. Failing that, a channel is
/// paired with the provider's own backup copy in its own playlist: the same
/// name with a trailing `*` ("ESPN *" beside "ESPN").
///
/// Same-playlist matching cannot use [canonicalChannelKey] on its own,
/// because it deliberately drops punctuation and quality tokens — "ESPN",
/// "ESPN *" and "ESPN HD" all collapse to the same key. Requiring the raw
/// names to differ only by that trailing marker, and requiring exactly one
/// counterpart, keeps a regional or quality variant from ever being chosen
/// automatically.
Map<String, ChannelLink> planAutoPairLinks({
  required List<Channel> channels,
  required Set<String> alreadyLinked,
  required List<Map<String, List<Channel>>> otherPlaylistsByKey,
}) {
      // Bucketed once per playlist rather than per source, so a catalog with
    // thousands of channels is still a linear pass plus one lookup each.
    final byNameCore = <String, List<Channel>>{};
    for (final channel in channels) {
      final core = channelNameCore(channel.name);
      if (core.isEmpty) continue;
      (byNameCore[core] ??= []).add(channel);
    }

    final links = <String, ChannelLink>{};
    for (final source in channels) {
      if (alreadyLinked.contains(source.rawId)) continue;
      final key = canonicalChannelKey(source.name);
      if (key.isEmpty) continue;
      Channel? cross;
      var ambiguous = false;
      for (final other in otherPlaylistsByKey) {
        final candidates = other[key];
        if (candidates == null || candidates.isEmpty) continue;
        if (cross != null || candidates.length > 1) {
          ambiguous = true;
          break;
        }
        cross = candidates.first;
      }
      // An ambiguous match in another playlist only rules out *that* target;
      // the provider's own backup copy is still unambiguous when there is
      // one, and leaving it unlinked is exactly what this pass is for.
      final target = cross != null && !ambiguous
          ? cross
          : backupCopyInPlaylist(
              source, byNameCore[channelNameCore(source.name)] ?? const []);
      if (target == null) continue;
      links[source.rawId] =
          (playlistId: target.playlistId, rawId: target.rawId);
    }
    return links;
  }

/// Combines playlist sessions and dispatches catalogue, visibility and favorite
/// changes. M3U playlists supply live channels; Xtream libraries load categories
/// and titles on demand. Existing viewer storage namespaces remain compatible.
class PlaylistManager extends ChangeNotifier {
  PlaylistManager(this._storage, this._catalogDb);

  final StorageService _storage;
  final CatalogDatabase _catalogDb;

  bool _deferredNotifyPending = false;
  int _changeRevision = 0;
  int get changeRevision => _changeRevision;
  int _liveRevision = 0;
  int get liveRevision => _liveRevision;
  Object? _liveCatalogueStamp;
  /// Bumped when a playlist's own presentation changes (layout, enabled flag,
  /// order) - a catalogue change that does not touch a channel object.
  int _profileRevision = 0;
  List<Channel>? _visibleLiveSnapshot;
  final Map<String, List<M3uGroup>> _groupSnapshots = {};
  final Map<(String, String), List<M3uGroup>> _playlistGroupSnapshots = {};

  /// Shared by the guide, sports matcher and player picker. Only live-catalogue
  /// changes invalidate this read-only view; library metadata cannot change it.
  List<Channel> get visibleLiveChannels => _visibleLiveSnapshot ??=
      List<Channel>.unmodifiable(visibleChannels(category: 'tv'));

  void notifyLibraryChanged() {
    _groupSnapshots.remove('vod');
    _groupSnapshots.remove('series');
    _playlistGroupSnapshots.removeWhere((key, _) => key.$2 != 'tv');
    _changeRevision++;
    _publishNotification();
  }

  /// Defer notifications raised during build, layout or paint until the frame ends.
  /// Synchronous mid-frame notifications can lose updates or trigger framework assertions in
  /// other listeners.
  @override
  void notifyListeners() {
    _groupSnapshots.clear();
    _playlistGroupSnapshots.clear();
    _changeRevision++;
    // Only the live catalogue can invalidate what the guide, Sports and the
    // player picker read. A plain notify - a favourite toggled, a score, an
    // artist/album library change - used to bump this as well, so every one of
    // them looked like a new channel list and missed the Sports restore cache.
    final stamp = _liveCatalogueStampOf();
    if (stamp != _liveCatalogueStamp) {
      _liveCatalogueStamp = stamp;
      _liveRevision++;
    }
    _visibleLiveSnapshot = null;
    _publishNotification();
  }

  /// Cheap structural fingerprint of everything [visibleLiveChannels] depends
  /// on: which sessions contribute, their channel lists (identity and length,
  /// so a reload/append counts), renames, and the hidden group/channel sets.
  int _liveCatalogueStampOf() {
    // The stored folder-layout flag groups the live catalogue too.
    var h = Object.hash(Channel.mutationEpoch, _profileRevision,
        _storage.getLiveCategoryFolders());
    for (final s in _sessions) {
      final list = s.hasCatalog ? s.liveChannels : s.channels;
      // Layout decides how the visible list is grouped and ordered, so a
      // playlist switched between organised and provider layout is a catalogue
      // change even when no channel object moved.
      h = Object.hash(h, s.profile.id, s.profile.enabled,
          s.profile.sportsOnly, s.profile.categoryLayout,
          identityHashCode(list), list.length);
      for (final group in s.hiddenGroups) {
        h = Object.hash(h, group);
      }
      for (final id in s.hiddenChannels) {
        h = Object.hash(h, id);
      }
    }
    // The merged view is what consumers read, but once a session loads it is a
    // pure function of the sessions above: walk them instead of building it.
    // Every notification used to allocate a list of every channel - tens of
    // thousands - just to read its length and its ends. Count plus the ends
    // still catches an emptied or replaced merge, and it cannot drift from the
    // getter because both read the same sessions in the same order.
    var count = 0;
    String? first;
    String? last;
    for (final s in _enabledSessionsSortedFor('tv')) {
      final list = s.hasCatalog ? s.liveChannels : s.channels;
      if (list.isEmpty) continue;
      first ??= list.first.id;
      last = list.last.id;
      count += list.length;
    }
    if (_sessions.isEmpty) {
      // Nothing to walk, so the merge can only come from somewhere else: a
      // harness that supplies its own list. In the app it is empty at this
      // point, so reading it costs nothing and a cleared list still counts.
      final visible = channels;
      if (visible.isNotEmpty) {
        count = visible.length;
        first = visible.first.id;
        last = visible.last.id;
      }
    }
    h = Object.hash(h, count == 0 ? -1 : count, first, last);
    return h;
  }

  void _publishNotification() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_deferredNotifyPending) return;
      _deferredNotifyPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _deferredNotifyPending = false;
        super.notifyListeners();
      });
      return;
    }
    super.notifyListeners();
  }

  Set<String> _favoriteIds = {};
  Set<String> _favoriteSeriesIds = {};

  final List<PlaylistSession> _sessions = [];

  /// Whichever session a foreground operation (adding/editing/syncing one
  /// playlist) is currently running against — `CatalogSyncBody` and the
  /// back-compat single-session-shaped getters below all reflect this one
  /// session, not a merge across every playlist. Multiple playlists never
  /// load in the foreground simultaneously — the blocking "Updating
  /// Content" screen is mandatory for every playlist add/sync, first or
  /// not (see `AddPlaylistScreen`) — so there's only ever one meaningful
  /// answer to "what's loading right now" at the UI layer.
  PlaylistSession? _foregroundSession;

  /// Loading state during initial restoration, before a foreground session exists to
  /// supply isLoading.
  bool _initializing = false;
  Future<void>? _restoreFuture;

  /// Completes when the existing restore finishes; never starts a second load.
  Future<void> get whenRestored => _restoreFuture ?? Future<void>.value();

  // --- Back-compat single-session-shaped getters ----------------------------
  // Used by CatalogSyncBody/CatalogSyncScreen and anywhere else that shows
  // "the operation currently in the foreground", not a merge across every
  // playlist.
  bool get isLoading =>
      _initializing || (_foregroundSession?.isLoading ?? false);
  String? get error {
    final foreground = _foregroundSession;
    // A null error means this operation succeeded. Falling back to another
    // playlist here makes a successful add/edit report an unrelated failure.
    if (foreground != null) return foreground.error;
    return anyPlaylistError;
  }

  /// Overall connection health for the home screen and refresh-all results.
  /// Individual add/edit results must use [error] instead.
  String? get anyPlaylistError => _enabledSessionsSorted
      .map((s) => s.error)
      .whereType<String>()
      .firstOrNull;

  DateTime? get lastLoaded => _foregroundSession?.lastLoaded;
  String? get loadingPhase => _foregroundSession?.loadingPhase;
  Map<String, int>? get lastLoadSummary => _foregroundSession?.lastLoadSummary;
  bool get isWarmingCatalog => _foregroundSession?.isWarmingCatalog ?? false;
  int get warmCatalogDone => _foregroundSession?.warmCatalogDone ?? 0;
  int get warmCatalogTotal => _foregroundSession?.warmCatalogTotal ?? 0;
  int get vodCatalogDone => _foregroundSession?.vodCatalogDone ?? 0;
  int get vodCatalogTotal => _foregroundSession?.vodCatalogTotal ?? 0;
  int get seriesCatalogDone => _foregroundSession?.seriesCatalogDone ?? 0;
  int get seriesCatalogTotal => _foregroundSession?.seriesCatalogTotal ?? 0;

  List<PlaylistProfile> get profiles => _sessions.map((s) => s.profile).toList()
    ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  List<PlaylistSession> get _enabledSessionsSorted =>
      _sessions.where((s) => s.profile.enabled).toList()
        ..sort((a, b) => a.profile.sortOrder.compareTo(b.profile.sortOrder));

  /// Same as [_enabledSessionsSorted], ordered by [tabCategory]'s own
  /// priority override instead of the shared base [PlaylistProfile
  /// .sortOrder] — see [PlaylistProfile.sortOrderFor]'s doc comment. Used
  /// by every getter below whose order is actually what the user sees
  /// rendered in that specific tab (channels/tvGroups/vodGroups/
  /// seriesGroups); everything else (connection retries, counts, favorite
  /// lists, ...) stays on the plain base order above since nothing about
  /// those is tab-specific or genuinely order-sensitive to the viewer.
  List<PlaylistSession> _enabledSessionsSortedFor(String tabCategory) =>
      _sessions.where((s) => s.profile.enabled).toList()
        ..sort((a, b) => a.profile
            .sortOrderFor(tabCategory)
            .compareTo(b.profile.sortOrderFor(tabCategory)));

  PlaylistSession? _sessionFor(String playlistId) {
    for (final s in _sessions) {
      if (s.profile.id == playlistId) return s;
    }
    return null;
  }

  /// Re-stamps channel display names after a rename, so the guide, Sports
  /// and the player picker all rebuild with the new name.
  void applyChannelNames() {
    for (final session in _sessions) {
      ChannelRenames.apply(session.channels);
      ChannelRenames.apply(session.liveChannels);
    }
    notifyListeners();
  }

  /// Re-read what a device transfer or a backup restore replaced and load the
  /// playlists again, in place.
  ///
  /// The playlist *list* itself can differ, so the sessions are rebuilt from
  /// storage rather than patched — `init` already clears and recreates them.
  /// Channel names are re-read too: the stored overrides changed underneath
  /// whatever map `ChannelRenames` was holding.
  Future<void> reloadFromStorage() async {
    ChannelRenames.bind(_storage);
    _foregroundSession = null;
    await init();
  }

  String categoryLayoutFor(String playlistId) {
    final session = _sessionFor(playlistId);
    return resolveLiveCategoryLayout(session?.profile.categoryLayout ?? 'auto',
        groupsForPlaylist(playlistId, 'tv'));
  }

  /// Whether this specific playlist is enabled — used by `PlaybackService`
  /// to block playback for a disabled playlist's channels, the per-channel
  /// replacement for what used to be one global "playlist enabled" toggle
  /// (`AppPreferences.playlistEnabled`) before multi-playlist support.
  bool isPlaylistEnabled(String playlistId) =>
      _sessionFor(playlistId)?.profile.enabled ?? false;

  /// Whether Sports hub may match events against this playlist's channels.
  /// Unknown playlists count as searched: a catalogue still restoring must
  /// not lose coverage to a flag nobody has read yet.
  bool isSearchedInSports(String playlistId) =>
      _sessionFor(playlistId)?.profile.includeSports ?? true;

  /// Channels the Sports hub may index: everything Live TV browses, plus any
  /// playlist that keeps its live catalogue for matching only.
  ///
  /// The browsable list comes first and unchanged, so a caller that already
  /// overrides [visibleLiveChannels] keeps the same index it had before.
  List<Channel> get sportsMatchChannels {
    final browsable = visibleLiveChannels;
    final seen = {for (final c in browsable) c.id};
    final extra = <Channel>[
      for (final s in _enabledSessionsSorted)
        if (s.profile.sportsOnly)
          for (final c in s.visibleChannels(category: 'tv'))
            if (seen.add(c.id)) c,
    ];
    return extra.isEmpty ? browsable : [...browsable, ...extra];
  }

  /// One playlist's channels for that same index, so a preferred playlist
  /// leads the matcher whether it is browsable or matching-only.
  List<Channel> sportsMatchChannelsFor(String playlistId) =>
      visibleChannels(playlistId: playlistId, category: 'tv');

  /// Playlists the hub may not suggest by itself. They stay in its channel
  /// index and in [visibleLiveChannels], so hand search and browsing still
  /// reach them.
  Set<String> get sportsSearchExcludedPlaylistIds => {
        for (final p in profiles)
          if (!p.includeSports) p.id,
      };

  /// True if an enabled playlist supplies a category catalogue — gates library UI
  /// (the TV Shows tab, Full Catalog Sync, etc.). With a mixed M3U +
  /// portal setup, that UI shows up because at least one playlist can use
  /// it; per-playlist screens (Group Management, Playlist Manager's detail
  /// panel) check `PlaylistProfile.hasCatalog` directly instead.
  bool get hasCatalog => _enabledSessionsSorted.any((s) => s.hasCatalog);

  // --- Init / migration -----------------------------------------------------

  /// With [restoreInBackground], only local account/settings setup blocks
  /// startup. A missing cache or slow provider must not trap the entire app
  /// behind the splash. The same restore continues and notifies the guide.
  Future<void> init({bool restoreInBackground = false}) async {
    // Set synchronously, before the first `await` — matches the old
    // single-playlist behavior where whatever's on screen the instant it
    // renders needs to already read "loading", not a flash of "no
    // channels found" from a still-empty, not-yet-started PlaylistManager.
    _initializing = true;
    notifyListeners();
    try {
      await _migrateLegacySinglePlaylist();
      await migrateStartupRefreshToPlaylists();
      await _reconcileFavoritesFromDbOnce();

      _catalogDb.isVodFavorite = (id) => _favoriteIds.contains(id);
      _catalogDb.isSeriesFavorite = (id) => _favoriteSeriesIds.contains(id);

      _favoriteIds = _storage.getFavorites();
      _favoriteSeriesIds = _storage.getFavoriteSeries();

      _sessions
        ..clear()
        ..addAll(_storage.getPlaylists().map((profile) => PlaylistSession(
              profile: profile,
              storage: _storage,
              catalogDb: _catalogDb,
              favoriteIds: () => _favoriteIds,
              favoriteSeriesIds: () => _favoriteSeriesIds,
              onNotify: notifyListeners,
              onLibraryNotify: notifyLibraryChanged,
            )));

      notifyListeners();
      // Every enabled playlist restores (from its own cache, or a fresh
      // network load if there's none yet) in parallel — each one notifies
      // independently via its own `onNotify`, so the UI fills in
      // playlist-by-playlist rather than waiting for the slowest one.
      _restoreFuture = _restoreSessions();
      if (!restoreInBackground) await _restoreFuture;
    } catch (_) {
      _initializing = false;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> _restoreSessions() async {
    try {
      await Future.wait(_enabledSessionsSorted.map(_restoreSession));
      // Wait for cached categories before resolving legacy layouts. An empty
      // or failed restore must not permanently choose the wrong presentation.
      for (final session in _sessions) {
        if (session.profile.categoryLayout == 'auto' &&
            session.tvGroups.isNotEmpty) {
          await updatePlaylist(session.profile
              .copyWith(categoryLayout: categoryLayoutFor(session.profile.id)));
        }
      }
    } finally {
      _initializing = false;
      notifyListeners();
    }
  }

  Future<void> _restoreSession(PlaylistSession session) async {
    session.error = null;
    try {
      await session.restoreOrLoad();
    } catch (error) {
      // Cache/platform failures must also be retryable without losing settings.
      session.error = 'Could not load playlist. Please try again.';
      debugPrint('Playlist restore failed: ${error.runtimeType}');
    }
  }

  /// Manual "Retry" action for the connection-failed empty state (Live TV,
  /// Movies/TV Shows). Only re-runs sessions that are actually in an error
  /// state — not every enabled playlist — so this can't turn into the same
  /// "hammer the server with more requests than it wants" problem
  /// `XtreamApiService.maxConnections` was added to prevent for the
  /// concurrent-category-fetch path; a manual, user-initiated single retry
  /// is a different, much smaller thing than that was.
  Future<void> retryFailedConnections() async {
    final failed =
        _enabledSessionsSorted.where((s) => s.error != null).toList();
    await Future.wait(failed.map(_restoreSession));
    notifyListeners();
  }

  /// Upgrading from the pre-multi-playlist version: the old single set of
  /// global scalar prefs (server/username/password, hidden/favorited
  /// groups, sync frequency) becomes one `PlaylistProfile` under a fixed,
  /// traceable id (`'migrated_default'`) rather than a random one — so
  /// support/logs can recognize it. Guarded so this only ever runs once.
  /// Hands the old device-wide "Update playlists at startup" to each playlist's
  /// own [PlaylistProfile.refreshAtStartup].
  ///
  /// On for every playlist of a viewer who had that switch on, off for every
  /// playlist of a viewer who did not — nobody's launch behavior changes under
  /// them, and from here the choice is per playlist. Runs once: a playlist
  /// added later keeps the per-playlist default, so the old answer cannot leak
  /// onto a playlist the viewer never made that choice about.
  @visibleForTesting
  Future<void> migrateStartupRefreshToPlaylists() async {
    if (_storage.getStartupRefreshMigrated()) return;
    final inherited = _storage.getUpdatePlaylistsAtStartup();
    await _storage.updatePlaylists((current) {
      if (current.isEmpty) return current;
      return [
        for (final profile in current)
          profile.copyWith(refreshAtStartup: inherited),
      ];
    });
    await _storage.setStartupRefreshMigrated();
  }

  Future<void> _migrateLegacySinglePlaylist() async {
    if (_storage.getMigratedToMultiPlaylist()) return;
    if (_storage.getPlaylists().isNotEmpty) {
      // Fresh install of a version that already has multi-playlist
      // support — nothing to migrate, but still guard so this check
      // itself doesn't run on every future launch.
      await _storage.setMigratedToMultiPlaylist(true);
      return;
    }

    const migratedId = 'migrated_default';
    final mode = _storage.getLegacyPlaylistMode();
    final m3uUrl = _storage.getLegacyM3uUrl();
    final xtreamServer = _storage.getLegacyXtreamServer();
    final hasLegacyPlaylist =
        (mode == 'xtream' && xtreamServer != null && xtreamServer.isNotEmpty) ||
            (mode == 'm3u' && m3uUrl != null && m3uUrl.isNotEmpty);

    if (hasLegacyPlaylist) {
      final profile = PlaylistProfile(
        id: migratedId,
        name: 'My Playlist',
        mode: mode,
        m3uUrl: m3uUrl,
        epgUrl: _storage.getLegacyEpgUrl(),
        xtreamServer: xtreamServer,
        xtreamUsername: _storage.getLegacyXtreamUsername(),
        xtreamPassword: _storage.getLegacyXtreamPassword(),
        enabled: _storage.getLegacyPlaylistEnabled(),
        sortOrder: 0,
        syncFrequencyHours: _storage.getLegacySyncFrequencyDays() * 24,
        createdAt: DateTime.now(),
      );
      await _storage.updatePlaylists((current) => [
            ...current.where((p) => p.id != migratedId),
            profile,
          ]);
      await _storage.setHiddenGroups(
          migratedId, _storage.getLegacyHiddenGroups());
      await _storage.setFavoritedGroups(
          migratedId, _storage.getLegacyFavoritedGroups());
      final legacyLastSync = _storage.getLegacyLastFullSyncAt();
      if (legacyLastSync != null) {
        await _storage.setLastFullSyncAt(migratedId, legacyLastSync);
      }

      // Existing favorite ids were saved before id-prefixing existed —
      // rewrite them to the new '$playlistId::$rawId' shape (see
      // Channel.playlistId's doc comment) or they'd silently stop
      // matching anything post-migration. This is the single most
      // failure-prone step in the whole migration; a bug here would
      // silently drop a user's favorites with no visible error.
      final oldFavorites = _storage.getFavorites();
      await _storage
          .setFavorites(oldFavorites.map((id) => '$migratedId::$id').toSet());
      final oldSeriesFavorites = _storage.getFavoriteSeries();
      await _storage.setFavoriteSeries(
          oldSeriesFavorites.map((id) => '$migratedId::series_$id').toSet());
    }

    await _storage.setMigratedToMultiPlaylist(true);
  }

  // --- Viewer profiles --------------------------------------------------
  // `ViewerProfileService` owns profile CRUD and the actual switch
  // sequence; this class only needs the two things a switch changes for
  // *catalog* state — which favorites are active, and whether group
  // visibility is a blocklist or an allowlist (see `PlaylistSession
  // ._loadViewerScopedState`'s doc comment).

  /// Called by `ViewerProfileService.switchTo` once the new viewer id is
  /// already persisted (`StorageService.setActiveViewerId`) — reloads every
  /// session's favorited/hidden-groups/hidden-channels state and re-stamps
  /// `isFavorite` on every already-loaded `Channel`/`XtreamSeries` for the
  /// newly-active viewer. Deliberately never touches the network — a
  /// profile switch should feel instant, and the actual catalog (as
  /// opposed to which parts of it are hidden/favorited) is shared across
  /// every viewer regardless.
  void applyActiveViewer() {
    _favoriteIds = _storage.getFavorites();
    _favoriteSeriesIds = _storage.getFavoriteSeries();
    for (final session in _sessions) {
      session.reloadViewerState();
      session.restampFavorites();
    }
    notifyListeners();
  }

  /// One-time migration safety net for moving favorites off
  /// `CatalogDatabase`'s own `is_favorite` column onto callback-based reads
  /// — see `CatalogDatabase.isVodFavorite`'s doc comment for the drift this
  /// closes. Unions every VOD/series row the database's column still has
  /// set into Main's prefs favorite set, so a favorite that somehow only
  /// ever made it into the database (not the prefs set `toggleFavorite`
  /// actually writes) doesn't silently disappear the moment this version
  /// stops reading that column. Runs at most once per install, ever —
  /// guarded, not once per launch — and only ever touches Main's keys
  /// (this runs before any viewer other than Main can exist).
  Future<void> _reconcileFavoritesFromDbOnce() async {
    if (_storage.getFavoritesDbReconciled()) return;
    final playlistIds = _storage.getPlaylists().map((p) => p.id).toList();
    if (playlistIds.isNotEmpty) {
      final dbVod = await _catalogDb.getAllFavoriteVod(playlistIds);
      final dbSeries = await _catalogDb.getAllFavoriteSeries(playlistIds);
      if (dbVod.isNotEmpty || dbSeries.isNotEmpty) {
        final favorites = _storage.getFavorites()
          ..addAll(dbVod.map((c) => c.id));
        final seriesFavorites = _storage.getFavoriteSeries()
          ..addAll(dbSeries.map((s) => s.id));
        await _storage.setFavorites(favorites);
        await _storage.setFavoriteSeries(seriesFavorites);
      }
    }
    await _storage.setFavoritesDbReconciled(true);
  }

  /// Resolve current preferences at player creation without rewriting cached rows.
  Map<String, String> playbackHeaders(Channel channel) => withPlaylistUserAgent(
      channel.httpHeaders,
      _sessionFor(channel.playlistId)?.profile.userAgent ?? '');

  /// Stable portal commands are resolved at playback, never during browsing.
  Future<Channel> resolvePlaybackChannel(Channel channel) async {
    if (!channel.url.startsWith('stalker:')) return channel;
    final session = _sessionFor(channel.playlistId);
    if (session == null ||
        !session.profile.enabled ||
        !session.profile.isStalker) {
      throw const PortalException('This portal playlist is unavailable.');
    }
    return _portalApi(session).resolve(channel);
  }

  StalkerPortalService _portalApi(PlaylistSession session) {
    final existing = session.catalogApi;
    if (existing is StalkerPortalService &&
        portalConnectionIdentity(existing.profile) ==
            portalConnectionIdentity(session.profile)) {
      return existing;
    }
    // A failed account edit must not keep using the previous account's session.
    existing?.dispose();
    final api = StalkerPortalService(session.profile);
    session.catalogApi = api;
    return api;
  }

  @override
  void dispose() {
    for (final session in _sessions) {
      session.catalogApi?.dispose();
    }
    super.dispose();
  }

  // --- Add / update / remove / enable ---------------------------------------

  Future<void> addPlaylist(PlaylistProfile profile) async {
    await _storage.updatePlaylists((current) => [...current, profile]);
    _sessions.add(PlaylistSession(
      profile: profile,
      storage: _storage,
      catalogDb: _catalogDb,
      favoriteIds: () => _favoriteIds,
      favoriteSeriesIds: () => _favoriteSeriesIds,
      onNotify: notifyListeners,
      onLibraryNotify: notifyLibraryChanged,
    ));
    notifyListeners();
  }

  /// An explicit organisation choice also leaves the temporary flat Live view.
  /// This changes presentation only; catalogue data is not reloaded.
  Future<void> setCategoryLayout(String playlistId, String layout) async {
    final session = _sessionFor(playlistId);
    if (session == null || !const {'organised', 'provider'}.contains(layout)) {
      return;
    }
    if (layout == 'organised') {
      await _storage.setLiveCategoryFolders(true);
    }
    // An explicit layout choice is a catalogue event even when the stored
    // value returns to what it already was: the grouping the viewer sees is
    // chosen here, not inferred from whether the strings differ.
    _profileRevision++;
    await updatePlaylist(session.profile.copyWith(categoryLayout: layout));
  }

  Future<void> updatePlaylist(PlaylistProfile profile) async {
    PlaylistProfile saved = profile;
    await _storage.updatePlaylists((current) {
      final index = current.indexWhere((p) => p.id == profile.id);
      if (index < 0) return current;
      final before = current[index];
      if (before.categoryLayout != profile.categoryLayout ||
          before.enabled != profile.enabled ||
          before.sortOrder != profile.sortOrder) {
        _profileRevision++;
      }
      // Provider-observed fields belong to the freshest stored record, so a
      // background update that landed while this edit was being made is not
      // rolled back by the edit's older snapshot.
      final merged = profile.copyWith();
      merged.lastWorkingServer = before.lastWorkingServer;
      merged.expiresAt = before.expiresAt;
      merged.maxConnections = before.maxConnections;
      merged.activeConnections = before.activeConnections;
      saved = merged;
      return [
        ...current.sublist(0, index),
        merged,
        ...current.sublist(index + 1),
      ];
    });
    final session = _sessionFor(profile.id);
    if (session != null) session.profile = saved;
    notifyListeners();
  }

  /// Request identity is not catalogue data. Saving it must not discard Sports
  /// matches, rescan channels or reconnect an already-playing stream.
  Future<void> setPlaylistUserAgent(String id, String value) async {
    if (playlistUserAgentError(value) != null) {
      throw const FormatException('Invalid user agent');
    }
    final session = _sessionFor(id);
    if (session == null) return;
    if (value == session.profile.userAgent) return;
    final updated = session.profile.copyWith(userAgent: value);
    final saved = await _storage.updatePlaylist(
        id, (stored) => stored.copyWith(userAgent: value));
    if (saved == null) return;
    session.profile = updated;
    _publishNotification();
  }

  Future<void> setPlaylistContent(String id,
      {required bool live, required bool movies, required bool series}) async {
    final session = _sessionFor(id);
    if (session == null ||
        !session.hasCatalog ||
        (!live && !movies && !series)) {
      return;
    }
    final liveChanged = live != session.profile.includeLive;
    await updatePlaylist(session.profile.copyWith(
        includeLive: live, includeMovies: movies, includeSeries: series));
    // Changing library choices never reloads the live catalogue.
    if (liveChanged) {
      await session.restoreOrLoad();
      notifyListeners();
    }
  }

  /// Commits a drag-reordered priority list for one tab — see
  /// `PlaylistProfile.liveSortOrder`'s doc comment. [orderedPlaylistIds]
  /// is every enabled playlist's id, first-to-last in the order the user
  /// just arranged them in [PlaylistPriorityScreen]; this stamps 0, 1, 2,
  /// ... onto that tab's override field for each one in turn. One storage
  /// write and one notify for the whole list, not one per playlist —
  /// dragging already fires this on every drop, and nothing here needs
  /// per-item granularity the way a single playlist's own settings edit
  /// does.
  Future<void> setCategoryPriority(
      String tabCategory, List<String> orderedPlaylistIds) async {
    final updated = await _storage.updatePlaylists((all) => all.map((p) {
          final index = orderedPlaylistIds.indexOf(p.id);
          if (index == -1) return p;
          return switch (tabCategory) {
            'tv' => p.copyWith(liveSortOrder: index),
            'vod' => p.copyWith(vodSortOrder: index),
            'series' => p.copyWith(seriesSortOrder: index),
            _ => p,
          };
        }).toList());
    for (final profile in updated) {
      final session = _sessionFor(profile.id);
      if (session != null) session.profile = profile;
    }
    notifyListeners();
  }

  Future<void> removePlaylist(String playlistId) async {
    await _storage.updatePlaylists(
        (current) => current.where((p) => p.id != playlistId).toList());
    _sessionFor(playlistId)?.catalogApi?.dispose();
    await _storage.setPortalCacheIdentity(playlistId, null);
    _sessions.removeWhere((s) => s.profile.id == playlistId);
    await _catalogDb.clearForPlaylist(playlistId);
    if (_foregroundSession?.profile.id == playlistId) _foregroundSession = null;
    notifyListeners();
  }

  /// Sets how this playlist takes part in the Sports hub in one write. The
  /// three states map onto [PlaylistProfile.includeSports] and
  /// [PlaylistProfile.sportsOnly], so "sports-only and switched off" cannot be
  /// stored, and one change is one storage write and one catalogue revision.
  ///
  /// Matching needs the live catalogue, so choosing sports-only on a catalogue
  /// playlist whose Live TV content is off turns that content back on; the
  /// channels stay out of browsing either way, so nothing visible changes.
  Future<void> setPlaylistSportsScope(
      String playlistId, PlaylistSportsScope scope) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    final profile = session.profile;
    var next = profile.copyWith(
        includeSports: scope != PlaylistSportsScope.off,
        sportsOnly: scope == PlaylistSportsScope.sportsOnly);
    final needsLive = next.sportsOnly && next.hasCatalog && !next.includeLive;
    if (needsLive) next = next.copyWith(includeLive: true);
    if (next.includeSports == profile.includeSports &&
        next.sportsOnly == profile.sportsOnly &&
        next.includeLive == profile.includeLive) {
      return;
    }
    await updatePlaylist(next);
    if (needsLive) {
      await session.restoreOrLoad();
      notifyListeners();
    }
  }

  Future<void> setPlaylistEnabled(String playlistId, bool enabled) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    session.profile = session.profile.copyWith(enabled: enabled);
    await updatePlaylist(session.profile);
    if (enabled && session.channels.isEmpty && session.liveChannels.isEmpty) {
      await session.restoreOrLoad();
    }
    notifyListeners();
  }

  /// Adds an alternate server URL for this playlist to fall back to when
  /// its primary can't be reached (see
  /// `PlaylistSession._connectWithFallback`). No connection is attempted
  /// here — an unreachable backup is exactly what this list is *for*, so
  /// refusing to save one that happens to be down right now would be
  /// backwards. Ignores blanks and anything already in the list
  /// (including the primary itself, which is always tried anyway).
  Future<void> addBackupServer(String playlistId, String server) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    final normalized = server.trim();
    if (normalized.isEmpty) return;
    final profile = session.profile;
    if (normalized == profile.xtreamServer ||
        profile.backupServers.contains(normalized)) {
      return;
    }
    final saved = await _storage.updatePlaylist(playlistId, (stored) {
      if (normalized == stored.xtreamServer ||
          stored.backupServers.contains(normalized)) {
        return stored;
      }
      stored.backupServers = [...stored.backupServers, normalized];
      return stored;
    });
    if (saved != null) {
      session.profile.backupServers = [...saved.backupServers];
    }
  }

  /// Records which server actually answered, so the next connect starts
  /// there. Called from the playback side too — a live stream that had to
  /// fall back to a backup mid-watch has just proven which server is
  /// carrying this account right now, and the catalog side should start
  /// from that one rather than rediscovering it on the next launch.
  Future<void> rememberWorkingServer(String playlistId, String server) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    if (session.profile.lastWorkingServer == server) return;
    session.profile.lastWorkingServer = server;
    await _storage.updatePlaylist(playlistId, (stored) {
      stored.lastWorkingServer = server;
      return stored;
    });
  }

  Future<void> removeBackupServer(String playlistId, String server) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    final saved = await _storage.updatePlaylist(playlistId, (stored) {
      stored.backupServers =
          stored.backupServers.where((s) => s != server).toList();
      // Whatever this playlist last connected through has to go too if it
      // was the server just removed, or the next connect would keep
      // preferring a hostname the user deliberately deleted.
      if (stored.lastWorkingServer == server) stored.lastWorkingServer = null;
      return stored;
    });
    if (saved != null) {
      session.profile.backupServers = [...saved.backupServers];
      session.profile.lastWorkingServer = saved.lastWorkingServer;
    }
  }

  /// Runs this playlist's fresh network load (Xtream login or M3U fetch),
  /// showing the blocking "Updating Content" screen the whole time — used
  /// by both a brand-new playlist's first add and re-saving an existing
  /// one's edited login details. Sets [_foregroundSession] so
  /// `CatalogSyncBody`'s progress fields reflect this specific playlist.
  /// Re-reads one Xtream playlist's connection usage without reloading its
  /// catalogue — one login request, see
  /// [PlaylistSession.refreshConnectionCount].
  Future<void> refreshConnectionCount(String playlistId) =>
      _sessionFor(playlistId)?.refreshConnectionCount() ?? Future.value();

  Future<void> loadPlaylist(String playlistId) async {
    final session = _sessionFor(playlistId);
    if (session == null) return;
    _foregroundSession = session;
    if (session.hasCatalog) {
      await session.loadFromCatalog();
    } else {
      final url = session.profile.m3uUrl;
      if (url != null && url.isNotEmpty) await session.loadFromUrl(url);
    }
    notifyListeners();
  }

  // --- Merged catalog getters ------------------------------------------------

  /// Live-browsable channels for every enabled playlist — `liveChannels`
  /// for an Xtream session, the flat M3U list for an M3U one (M3U mode has
  /// no separate live/VOD/series storage split, unlike Xtream).
  /// The guide's empty-state check runs during ordinary widget rebuilds.
  /// Inspect source lengths rather than allocating a merged 80k-entry list.
  bool get hasLiveChannels => _sessions.any((s) =>
      s.profile.enabled &&
      !s.profile.sportsOnly &&
      (s.hasCatalog ? s.liveChannels : s.channels).isNotEmpty);

  List<Channel> get channels => _enabledSessionsSortedFor('tv')
      .expand((s) => s.hasCatalog ? s.liveChannels : s.channels)
      .toList();

  List<Channel> get allCachedVod =>
      _enabledSessionsSortedFor('vod').expand((s) => s.allCachedVod).toList();
  List<XtreamSeries> get allCachedSeries => _enabledSessionsSortedFor('series')
      .expand((s) => s.allCachedSeries)
      .toList();

  /// Shared immutable category views last until a catalogue/visibility notification.
  List<M3uGroup> _groups(String type) => _groupSnapshots.putIfAbsent(
      type,
      () => List.unmodifiable(_enabledSessionsSortedFor(type)
          .where((s) => type != 'tv' || !s.profile.sportsOnly)
          .expand((s) => groupsForPlaylist(s.profile.id, type))));
  List<M3uGroup> get tvGroups => _groups('tv');

  /// Live TV's category column with a title several playlists carry merged
  /// into one row.
  ///
  /// Two providers both offering "USA", "Sports" and "Movies" used to produce
  /// six rows, three of them a repeat of another; the column now lists each
  /// title once, and selecting it already reads that title's channels from
  /// every playlist (`visibleChannels(groupTitle:)`). A title only one
  /// playlist has keeps that playlist's row, and a single enabled playlist
  /// gets its own list back unchanged.
  ///
  /// Rows that stand for more than one playlist use [allPlaylistsGroupId];
  /// group preferences expand that to the playlists that have the title.
  List<M3uGroup> get mergedTvGroups =>
      _groupSnapshots.putIfAbsent('tv:merged', () {
        // Built from [tvGroups] (already merged across the enabled playlists)
        // and split back by playlist, so a harness that supplies its own
        // categories gets the same merge as the app.
        final byPlaylist = <String, List<M3uGroup>>{};
        final order = <String>[];
        for (final group in tvGroups) {
          final list = byPlaylist[group.playlistId];
          if (list == null) {
            byPlaylist[group.playlistId] = [group];
            order.add(group.playlistId);
          } else {
            list.add(group);
          }
        }
        // singleColumn: the sorted tree is built per playlist id, so a
        // per-playlist row keeps producing its own "Sports" folder and its
        // own guide row. One id for the column is what makes it one tree.
        return List.unmodifiable(mergeCategories([
          for (final id in order) byPlaylist[id]!,
        ], singleColumn: true));
      });
  /// "Merge and Organize Playlists" (Settings > Playlists & guide): one
  /// row for a title every enabled playlist carries, instead of one set
  /// per playlist. On unless the viewer turned it off — two playlists
  /// carrying the same title already select from every copy, so merging
  /// only shows what tapping the row does.
  bool get mergePlaylistsAcrossProviders => _storage.getMergePlaylists();
  /// The Live TV category column source: merged rows when the switch is on,
  /// each playlist's own rows when it is off. The switch is part of the
  /// column's cache key (see `_liveCategories`), so flipping it rebuilds.
  List<M3uGroup> liveTvColumnGroups() =>
      mergePlaylistsAcrossProviders ? mergedTvGroups : tvGroups;
  /// Persists the switch and re-publishes so the column rebuilds from the
  /// other source on the next frame.
  Future<void> setMergePlaylists(bool merged) async {
    await _storage.setMergePlaylists(merged);
    notifyListeners();
  }

  /// Categories the viewer filed into a folder by hand, keyed by
  /// `categoryFolderKey(title)` — see `StorageService.getCategoryFolders`.
  Map<String, String> get categoryFolders =>
      Map.unmodifiable(_storage.getCategoryFolders());

  /// Files a category under [folder] ("Sports", "Entertainment / Movies"),
  /// or clears the choice when [folder] is null or empty. Notifies so the
  /// category column rebuilds with the new placement.
  Future<void> setCategoryFolder(String title, String? folder) async {
    final next = Map<String, String>.from(_storage.getCategoryFolders());
    final key = categoryFolderKey(title);
    if (folder == null || folder.trim().isEmpty) {
      next.remove(key);
    } else {
      next[key] = folder.trim();
    }
    await _storage.setCategoryFolders(next);
    notifyListeners();
  }
  List<M3uGroup> get vodGroups => _groups('vod');
  List<M3uGroup> get seriesGroups => _groups('series');
  List<M3uGroup> groupsForPlaylist(String id, String type) =>
      _playlistGroupSnapshots.putIfAbsent((id, type), () {
        final session = _sessionFor(id);
        if (session == null) return const [];
        return List.unmodifiable(switch (type) {
          'tv' => session.tvGroups,
          'vod' => session.vodGroups,
          _ => session.seriesGroups
        });
      });
  Future<void> ensureLibraryCategoriesFor(String id) =>
      _sessionFor(id)?.ensureLibraryCategories() ?? Future.value();

  int? vodCategoryTotalCount(String playlistId, String categoryName) =>
      _sessionFor(playlistId)?.vodCategoryTotalCountFor(categoryName);
  int? seriesCategoryTotalCount(String playlistId, String categoryName) =>
      _sessionFor(playlistId)?.seriesCategoryTotalCountFor(categoryName);

  Map<String, int>? summaryFor(String playlistId) =>
      _sessionFor(playlistId)?.lastLoadSummary;
  DateTime? lastLoadedFor(String playlistId) =>
      _sessionFor(playlistId)?.lastLoaded;

  /// This playlist's own display name — used by the merged group columns
  /// to label a divider row wherever two playlists' groups meet, so it's
  /// clear which playlist the groups below it belong to. Empty string
  /// (not null) if the playlist's since been removed out from under a
  /// still-rendering frame, so a stale divider reads as blank rather than
  /// throwing.
  String playlistNameFor(String playlistId) =>
      _sessionFor(playlistId)?.profile.name ?? '';

  /// The playlists a group preference really applies to. A merged category row
  /// ([allPlaylistsGroupId]) stands for every playlist that carries the title,
  /// so hiding or starring it must reach all of them — otherwise the row would
  /// hide on one playlist and reappear from the other.
  List<String> _groupCarriers(String playlistId, String title, String type) {
    if (playlistId != allPlaylistsGroupId) return [playlistId];
    final wanted = mergeKey(title);
    return [
      for (final session in _enabledSessionsSortedFor(type))
        if (groupsForPlaylist(session.profile.id, type)
            .any((group) => mergeKey(group.title) == wanted))
          session.profile.id,
    ];
  }

  bool isGroupFavorited(String playlistId, String title) => _groupCarriers(
          playlistId, title, 'tv')
      .any((id) => _sessionFor(id)?.isGroupFavorited(title) ?? false);

  Set<String> hiddenGroupsFor(String playlistId) =>
      _sessionFor(playlistId)?.hiddenGroups ?? {};

  /// Live TV only — see [AppConstants.keyHiddenChannels]'s doc comment.
  bool isChannelHidden(Channel channel) =>
      _sessionFor(channel.playlistId)?.hiddenChannels.contains(channel.rawId) ??
      false;

  Future<void> toggleChannelHidden(Channel channel) =>
      _sessionFor(channel.playlistId)?.toggleChannelHidden(channel.rawId) ??
      Future.value();

  /// [epgId] null clears a channel's manual EPG assignment — see
  /// [Channel.epgIdOverride]'s doc comment.
  Future<void> setEpgIdOverride(Channel channel, String? epgId) =>
      _sessionFor(channel.playlistId)?.setEpgIdOverride(channel.rawId, epgId) ??
      Future.value();

  /// Every channel whose current EPG assignment was set by "Auto-Pair
  /// Channels" rather than picked by hand, across every enabled playlist
  /// — feeds "Unpair Channels"' confirmation count before it actually
  /// runs. See [PlaylistSession.autoPairedEpgOverrides]'s doc comment.
  int get autoPairedEpgOverrideCount => _enabledSessionsSorted.fold(
      0, (sum, s) => sum + s.autoPairedEpgOverrides.length);

  /// Undo automatic EPG assignments while preserving manual selections. Return the number
  /// cleared.
  Future<int> unpairAutoEpgOverrides() async {
    var count = 0;
    for (final session in _enabledSessionsSorted) {
      for (final rawId in session.autoPairedEpgOverrides.toList()) {
        await session.setEpgIdOverride(rawId, null);
        count++;
      }
    }
    return count;
  }

  Future<void> removeAutomaticGuideSource(String prefix) async {
    for (final session in _sessions) {
      await session.removeAutomaticGuideSource(prefix);
    }
  }

  /// The manually-linked equivalent channel on another playlist, if this
  /// one has been given one — see [AppConstants.keyChannelLinks]'s doc
  /// comment. Null for the overwhelming majority of channels (no link
  /// set). Callers that want the actual live [Channel] this points at,
  /// not just the raw (playlistId, rawId) pair, use [resolveChannelLink].
  ChannelLink? channelLinkFor(Channel channel) =>
      _sessionFor(channel.playlistId)?.channelLinks[channel.rawId];

  /// Setting [link] also fills an unset reciprocal link on the target. Never overwrite an
  /// existing target link. Clearing removes only this channel's direction.
  Future<void> setChannelLink(Channel channel, ChannelLink? link) async {
    final session = _sessionFor(channel.playlistId);
    if (session == null) return;
    await session.setChannelLink(channel.rawId, link);
    if (link == null) return;
    final targetSession = _sessionFor(link.playlistId);
    if (targetSession != null &&
        !targetSession.channelLinks.containsKey(link.rawId)) {
      await targetSession.setChannelLink(
          link.rawId, (playlistId: channel.playlistId, rawId: channel.rawId));
    }
  }

  /// See [autoPairedEpgOverrideCount]'s doc comment — same idea, for
  /// cross-playlist channel links instead of EPG assignments.
  int get autoPairedChannelLinkCount => _enabledSessionsSorted.fold(
      0, (sum, s) => sum + s.autoPairedChannelLinks.length);

  /// See [unpairAutoEpgOverrides]'s doc comment — same idea, for
  /// cross-playlist channel links instead of EPG assignments.
  Future<int> unpairAutoChannelLinks() async {
    var count = 0;
    for (final session in _enabledSessionsSorted) {
      for (final rawId in session.autoPairedChannelLinks.toList()) {
        await session.setChannelLink(rawId, null);
        count++;
      }
    }
    return count;
  }

  /// Resolves a [ChannelLink] to the actual live [Channel] it points at —
  /// null if that playlist's since been removed/disabled, or that
  /// specific channel's since disappeared from a refreshed catalog (a
  /// provider dropping/renaming a channel). Searches `liveChannels`/
  /// `channels` directly (bypassing [visibleChannels]'s hidden-channel
  /// filtering, [Channel.epgId] resolution, etc.) — a link should still
  /// resolve to a channel the user has deliberately hidden, since hiding
  /// it from normal browsing isn't the same as wanting it excluded from
  /// failover.
  Channel? resolveChannelLink(ChannelLink link) {
    final session = _sessionFor(link.playlistId);
    if (session == null) return null;
    final all = session.hasCatalog ? session.liveChannels : session.channels;
    for (final c in all) {
      if (c.rawId == link.rawId) return c;
    }
    return null;
  }

  // --- Stations -------------------------------------------------------------
  //
  // Groups of the same service across playlists, seeded from the merged live
  // list the guide reads and edited only through split/dismiss. Built lazily
  // against the live catalogue stamp rather than in notifyListeners: seeding
  // reads every channel, and a notification can arrive during a build.
  // See docs/superpowers/specs/2026-12-03-station-view-design.md.

  List<Station>? _stationsCache;
  Object? _stationsStamp;
  String? _stationsFingerprint;
  Future<void>? _stationsWrite;
  Map<String, Station>? _stationIndex;
  Map<String, String>? _stationIdByChannel;
  Map<String, String>? _stationRowChoices;
  String? _stationRowChoicesKey;
  Map<String, Channel>? _liveChannelsByIdCache;
  Object? _liveChannelsByIdStamp;
  bool Function(String epgId)? _stationCoverage;
  int Function()? _stationCoverageRevision;

  /// Binds the guide's coverage answer for station rows: whether it has any
  /// programme for a channel, and a revision that moves when that can change.
  ///
  /// The manager never reads the EPG itself — the player has no business doing
  /// so — but the guide row's feed choice (design rule 2) depends on it, and a
  /// bound method on `EpgService`'s in-memory `_withData` set keeps the check a
  /// hash lookup. A row is resolved once per station, not per frame.
  void bindStationCoverage({
    required bool Function(String epgId) hasPrograms,
    required int Function() revision,
  }) {
    _stationCoverage = hasPrograms;
    _stationCoverageRevision = revision;
    _stationRowChoices = null;
    _stationRowChoicesKey = null;
  }

  /// Every live channel a station member can resolve to, by composite id.
  /// Built from the merged list (so a harness that supplies its own catalogue
  /// still resolves) plus each session's own list (so a member in a playlist
  /// that is not browsable right now still counts as existing).
  Map<String, Channel> get _liveChannelsById {
    final stamp = _liveCatalogueStampOf();
    final cached = _liveChannelsByIdCache;
    if (cached != null && stamp == _liveChannelsByIdStamp) return cached;
    final index = <String, Channel>{};
    for (final channel in channels) {
      if (Channel.isLiveId(channel.rawId)) index[channel.id] = channel;
    }
    for (final channel in mergedChannels(category: 'tv')) {
      if (Channel.isLiveId(channel.rawId)) index[channel.id] = channel;
    }
    _liveChannelsByIdCache = index;
    _liveChannelsByIdStamp = stamp;
    return index;
  }

  /// The live channel behind [id] across the playlists, if one still carries
  /// it. A saved Sports pick needs this before any matching pass has run.
  Channel? liveChannelById(String id) => _liveChannelsById[id];

  /// The member id that represents each station in the guide.
  ///
  /// Memoised on the station list's identity, the guide's coverage revision
  /// and the preferred playlist, so a catalogue-wide reseed costs one lookup
  /// per member and rendering a row reads a map.
  Map<String, String> _stationRows() {
    final all = stations;
    final revision = _stationCoverageRevision?.call() ?? 0;
    final preferredPlaylist = _storage.getSportsPreferredPlaylistId();
    final key = '${identityHashCode(all)}:$revision:$preferredPlaylist';
    final cached = _stationRowChoices;
    if (cached != null && _stationRowChoicesKey == key) return cached;
    final byId = _liveChannelsById;
    final coverage = _stationCoverage ?? (String _) => false;
    final rows = <String, String>{};
    for (final station in all) {
      if (!station.isStation) continue;
      final members = <Channel>[];
      for (final member in station.members) {
        final channel = byId[member.channelId];
        if (channel == null) continue;
        if (!isPlaylistEnabled(channel.playlistId)) continue;
        members.add(channel);
      }
      if (members.length < 2) continue;
      final row = StationPreference.rowFor(
        members: members,
        preferred: station.preferred,
        preferredPlaylistId: preferredPlaylist,
        hasPrograms: coverage,
      );
      if (row != null) rows[station.id] = row.id;
    }
    _stationRowChoices = rows;
    _stationRowChoicesKey = key;
    return rows;
  }

  /// How many playable feeds the guide row at [channel] stands for. One for a
  /// channel that is not in a station — the badge only appears above one.
  int feedCountFor(Channel channel) {
    final station = stationForChannel(channel);
    if (station == null || !station.isStation) return 1;
    final byId = _liveChannelsById;
    var count = 0;
    for (final member in station.members) {
      final memberChannel = byId[member.channelId];
      if (memberChannel == null) continue;
      if (!isPlaylistEnabled(memberChannel.playlistId)) continue;
      count++;
    }
    return count < 2 ? 1 : count;
  }

  /// The row a channel id resolves to in the merged guide. A member that is not
  /// its station's chosen row still resolves to that row, so resume and history
  /// land on the station instead of on nothing.
  Channel? stationRowForChannelId(String channelId) {
    final station = _stationIndexFor()[channelId];
    if (station == null || !station.isStation) return null;
    final rowId = _stationRows()[station.id];
    final byId = _liveChannelsById;
    return rowId == null ? null : byId[rowId];
  }

  /// Resolves once the last station write has hit storage. Seeding and split
  /// both persist, and tests (and the settings screen) need a point to wait on.
  Future<void> get stationsWritten => _stationsWrite ?? Future.value();

  List<Station> get stations {
    final stamp = _liveCatalogueStampOf();
    final cached = _stationsCache;
    if (cached != null && stamp == _stationsStamp) return cached;
    // The *uncollapsed* merged list: seeding has to see every member, or a
    // second pass would find one channel per station and dissolve it.
    final seeded = seedStations(
      channels: mergedChannels(category: 'tv'),
      existing: cached ?? _storage.getStations(),
    );
    _stationsCache = seeded;
    _stationIndex = null;
    _stationIdByChannel = null;
    _stationsStamp = stamp;
    final fingerprint = _stationsFingerprintOf(seeded);
    if (fingerprint != _stationsFingerprint) {
      _stationsFingerprint = fingerprint;
      _stationsWrite = _storage.setStations(_persisted(seeded));
    }
    return seeded;
  }

  /// The station a channel belongs to, or null for a channel the seeder left
  /// alone (a lone channel, or one inside a refused group).
  Station? stationForChannel(Channel channel) => _stationIndexFor()[channel.id];

  Map<String, Station> _stationIndexFor() {
    final index = _stationIndex;
    if (index != null) return index;
    final fresh = <String, Station>{};
    for (final station in stations) {
      for (final member in station.members) {
        fresh[member.channelId] = station;
      }
    }
    _stationIndex = fresh;
    return fresh;
  }

  /// Channel id -> the station that holds it, for every multi-member station.
  /// Kept apart from [_stationIndexFor] because the guide wants a station id
  /// and would otherwise carry the whole object into a per-call map.
  Map<String, String> get _stationIdsOfChannels {
    final cached = _stationIdByChannel;
    if (cached != null) return cached;
    final map = <String, String>{};
    for (final station in stations) {
      if (!station.isStation) continue;
      for (final member in station.members) {
        map[member.channelId] = station.id;
      }
    }
    _stationIdByChannel = map;
    return map;
  }

  /// A station's members as live channels, in stored order — a member whose
  /// playlist or channel has gone resolves to nothing and is skipped.
  List<Channel> membersFor(Station station) => [
        for (final member in station.members)
          if (resolveChannelLink(
              (playlistId: member.playlistId, rawId: member.rawId))
              case final channel?)
            channel,
      ];

  List<Channel> membersForChannelId(String channelId) {
    for (final station in stations) {
      if (station.members.any((m) => m.channelId == channelId)) {
        return membersFor(station);
      }
    }
    return const [];
  }

  /// What the player should try after [channel] fails: the viewer's explicit
  /// link first (a deliberate ESPN -> ESPN2 pairing is not a station, so no
  /// station rule may outrank it), then the station's other members with the
  /// viewer's pick first. Deduped, and only channels whose playlist is enabled
  /// — a target nobody may play is not a target.
  List<Channel> failoverTargetsFor(Channel channel) {
    final targets = <Channel>[];
    final seen = {channel.id};
    void offer(Channel? candidate) {
      if (candidate == null || !isPlaylistEnabled(candidate.playlistId)) return;
      if (seen.add(candidate.id)) targets.add(candidate);
    }

    final link = channelLinkFor(channel);
    if (link != null) offer(resolveChannelLink(link));

    final station = stationForChannel(channel);
    if (station == null) return targets;
    final preferred = station.preferred;
    if (preferred != null && preferred.channelId != channel.id) {
      offer(resolveChannelLink(
          (playlistId: preferred.playlistId, rawId: preferred.rawId)));
    }
    for (final member in station.members) {
      if (member.channelId == channel.id) continue;
      offer(resolveChannelLink(
          (playlistId: member.playlistId, rawId: member.rawId)));
    }
    return targets;
  }

  /// Known lighter-copy candidates for Multiview's automatic switch: the
  /// viewer's channel link, the other station members, and the provider's own
  /// backup copy in the same playlist. Only enabled live channels are offered.
  /// No stream is probed here, so no extra provider connection is opened.
  List<Channel> lighterCopyCandidatesFor(Channel channel) {
    final targets = <Channel>[];
    final seenIds = {channel.id};
    final seenUrls = {channel.url};
    void offer(Channel? candidate) {
      if (candidate == null) return;
      if (!isPlaylistEnabled(candidate.playlistId)) return;
      if (!Channel.isLiveId(candidate.rawId)) return;
      if (candidate.url.isEmpty || candidate.url == channel.url) return;
      if (seenIds.add(candidate.id) && seenUrls.add(candidate.url)) {
        targets.add(candidate);
      }
    }

    for (final candidate in failoverTargetsFor(channel)) {
      offer(candidate);
    }
    final playlistChannels = mergedChannels(category: 'tv')
        .where((candidate) => candidate.playlistId == channel.playlistId)
        .toList();
    offer(backupCopyInPlaylist(channel, playlistChannels));
    return targets;
  }

  /// Gives [channel] its own station and records the blocks that stop seeding
  /// from putting it back with the others.
  Future<void> splitStation(Channel channel) async {
    final station = stationForChannel(channel);
    if (station == null) return;
    final mine = StationMember(
        playlistId: channel.playlistId, rawId: channel.rawId);
    final others = [
      for (final member in station.members)
        if (member != mine) member,
    ];
    if (others.isEmpty) return;
    final blocks = {
      ...station.blockedKeys,
      for (final other in others) stationPairKey(mine, other),
    };
    final rest = others.length > 1
        ? Station(
            id: station.id,
            members: others,
            preferred: station.preferred == mine ? null : station.preferred,
            manual: true,
            blockedKeys: station.blockedKeys,
          )
        : Station(
            id: 'manual:${others.first.channelId}',
            members: others,
            manual: true,
            splitFrom: station.id,
            blockedKeys: blocks,
          );
    await _setStations([
      for (final existing in stations)
        if (existing.id != station.id) existing,
      rest,
      Station(
          id: 'manual:${mine.channelId}',
          members: [mine],
          manual: true,
          splitFrom: station.id,
          blockedKeys: blocks),
    ]);
  }

  /// "These are not the same channel": every member becomes its own manual
  /// station, each blocking the rest, so no reseed can rejoin them.
  Future<void> dismissStation(Station station) async {
    if (station.members.isEmpty) return;
    final singles = [
      for (final member in station.members)
        Station(
          id: 'manual:${member.channelId}',
          members: [member],
          manual: true,
          splitFrom: station.id,
          blockedKeys: {
            ...station.blockedKeys,
            for (final other in station.members)
              if (other != member) stationPairKey(member, other),
          },
        ),
    ];
    await _setStations([
      for (final existing in stations)
        if (existing.id != station.id) existing,
      ...singles,
    ]);
  }

  /// Puts the feeds a split or a dismissal set aside back into one station.
  /// [splitFrom] is the id of the station they came from: the parent keeps that
  /// id while it still has two members, so the rejoined station reuses it and
  /// the next reseed recognises the group instead of inventing a second id.
  ///
  /// The blocks this group recorded are dropped, but only the pairs *inside* it
  /// — a pair blocked by an earlier, unrelated split stays blocked.
  Future<void> rejoinStation(String splitFrom) async {
    final group = [
      for (final station in stations)
        if (station.id == splitFrom || station.splitFrom == splitFrom) station,
    ];
    final members = <StationMember>[];
    for (final station in group) {
      for (final member in station.members) {
        if (!members.contains(member)) members.add(member);
      }
    }
    if (group.length < 2 || members.length < 2) return;
    final parent = group.where((s) => s.id == splitFrom).firstOrNull;
    final internal = <String>{};
    for (var i = 0; i < members.length; i++) {
      for (var j = i + 1; j < members.length; j++) {
        internal.add(stationPairKey(members[i], members[j]));
      }
    }
    final blocked = <String>{
      for (final station in group) ...station.blockedKeys,
    }..removeAll(internal);
    final preferred = parent?.preferred;
    await _setStations([
      for (final station in stations)
        if (station.id != splitFrom && station.splitFrom != splitFrom) station,
      Station(
        id: splitFrom,
        members: members,
        preferred: members.contains(preferred) ? preferred : null,
        manual: true,
        blockedKeys: blocked,
      ),
    ]);
  }

  Future<void> _setStations(List<Station> next) async {
    final sorted = [...next]..sort((a, b) => a.id.compareTo(b.id));
    _stationsCache = sorted;
    _stationIndex = null;
    _stationIdByChannel = null;
    _stationsStamp = _liveCatalogueStampOf();
    _stationsFingerprint = _stationsFingerprintOf(sorted);
    _stationsWrite = _storage.setStations(_persisted(sorted));
    notifyListeners();
    await _stationsWrite;
  }

  /// Only what a reseed cannot recreate: the viewer's own edits. An automatic
  /// station is a pure function of the catalogue and its id is the hash of its
  /// members, so storing it bought nothing — and on a real account there are
  /// thousands of them, which meant a half-megabyte blob written on the UI
  /// thread at startup and decoded on every open.
  static List<Station> _persisted(List<Station> stations) => [
        for (final station in stations)
          if (station.manual) station,
      ];

  static String _stationsFingerprintOf(List<Station> stations) => [
        for (final station in stations)
          [
            station.id,
            for (final member in station.members) member.channelId,
            station.preferred?.channelId ?? '',
            station.manual ? 'm' : 'a',
            (station.blockedKeys.toList()..sort()).join(','),
          ].join('~')
      ].join(';');

  /// Buckets every channel in [source] by [canonicalChannelKey] — built
  /// once per source and reused across every candidate channel it's
  /// compared against, rather than recomputing/comparing token sets
  /// pairwise for every single pair (quadratic — noticeable on a real
  /// multi-thousand-channel catalog, not just in theory).
  Map<String, List<Channel>> _channelsByKey(Iterable<Channel> source) {
    final map = <String, List<Channel>>{};
    for (final c in source) {
      final key = canonicalChannelKey(c.name);
      if (key.isEmpty) continue;
      (map[key] ??= []).add(c);
    }
    return map;
  }

  /// "Auto-Pair Channels" for channel links — see
  /// `ChannelLinkingScreen`'s own doc comment and [planAutoPairLinks] for
  /// the actual rule. Skips any channel that already has a link — running
  /// this again only fills in gaps, it never revisits a previous pairing
  /// (auto or manual). Returns every channel's composite `id` this pass
  /// actually linked, so the caller can offer to review just those.
  Future<Set<String>> autoPairChannelLinks() async {
    final sessions = _enabledSessionsSorted;
    // Match only visible channels, keeping work bounded to entries that the result-review UI
    // can show.
    final visibleBySession = <PlaylistSession, List<Channel>>{
      for (final s in sessions)
        s: visibleChannels(playlistId: s.profile.id, category: 'tv'),
    };
    final byKeyPerSession = <PlaylistSession, Map<String, List<Channel>>>{
      for (final s in sessions) s: _channelsByKey(visibleBySession[s]!),
    };

    final paired = <String>{};
    for (final session in sessions) {
      final channels = visibleBySession[session]!;
      // Accumulate links in memory and persist once through setChannelLinksBulk, avoiding a
      // full growing-map write per match.
      final newLinks = planAutoPairLinks(
        channels: channels,
        alreadyLinked: session.channelLinks.keys.toSet(),
        otherPlaylistsByKey: [
          for (final other in sessions)
            if (!identical(other, session)) byKeyPerSession[other]!,
        ],
      );
      for (final channel in channels) {
        if (newLinks.containsKey(channel.rawId)) paired.add(channel.id);
      }
      await session.setChannelLinksBulk(newLinks);
    }
    return paired;
  }

  /// "Auto-Pair Channels" for EPG assignment — see
  /// `EpgChannelMatchingScreen`'s own doc comment. Same unambiguous-
  /// exact-match-only rule as [autoPairChannelLinks]; also skips a
  /// channel that's already showing real program data (an exact-id
  /// automatic match, or a previous assignment) — nothing to fix there.
  Future<Set<String>> autoPairEpgIds(EpgService epg) async {
    final byKey = <String, List<String>>{};
    for (final entry in epg.channelCatalog.entries) {
      final key = canonicalChannelKey(entry.value);
      if (key.isEmpty) continue;
      (byKey[key] ??= []).add(entry.key);
    }

    final paired = <String>{};
    // Ids already serving some channel's listings. Two guides regularly
    // publish the same display name ("ESPN"), and an id in use must never be
    // handed to a second channel.
    final claimed = <String>{
      for (final session in _enabledSessionsSorted)
        for (final channel
            in visibleChannels(playlistId: session.profile.id, category: 'tv'))
          if (epg.hasPrograms(channel.epgId)) channel.epgId,
    };
    for (final session in _enabledSessionsSorted) {
      // Same two fixes as autoPairChannelLinks (visible channels only,
      // one bulk write per session instead of one per match) — see that
      // method's own doc comments for why both matter.
      final newOverrides = <String, String>{};
      for (final channel
          in visibleChannels(playlistId: session.profile.id, category: 'tv')) {
        if (channel.epgIdOverride != null) continue;
        if (epg.hasPrograms(channel.epgId)) continue;
        final key = canonicalChannelKey(channel.name);
        if (key.isEmpty) continue;
        final candidates = byKey[key];
        if (candidates == null || candidates.isEmpty) continue;
        // Requiring exactly one candidate used to drop the pairing entirely
        // once a second guide named the same channel, which left a newly
        // added feed's listings attached to nobody. Take the first unused id;
        // only stay out of it when every candidate is already in service.
        String? pick;
        for (final candidate in candidates) {
          if (claimed.contains(candidate)) continue;
          pick = candidate;
          break;
        }
        if (pick == null) continue;
        newOverrides[channel.rawId] = pick;
        claimed.add(pick);
        paired.add(channel.id);
      }
      await session.setEpgIdOverridesBulk(newOverrides);
    }
    return paired;
  }

  List<PortalGuideSource> portalGuideSources() => [
        for (final session in _enabledSessionsSorted)
          if (session.profile.isStalker &&
              session.profile.includeLive &&
              !session.profile.sportsOnly &&
              session.profile.allEpgUrls.isEmpty)
            (
              id: session.profile.id,
              load: () async {
                if (!session.profile.enabled || !session.profile.isStalker) {
                  return <EpgRow>[];
                }
                return _portalApi(session).guideRows();
              }
            ),
      ];

  /// Feed selection shared by automatic refresh and guide settings. A
  /// playlist can configure several guides (see [PlaylistProfile.allEpgUrls]);
  /// each becomes its own source, so a slow or broken feed leaves the others'
  /// stored programmes untouched.
  List<EpgSource> epgSources() {
    final sources = <EpgSource>[];
    // A matching-only playlist's channels are not browsable, so its guide
    // would be downloaded and stored for nothing — the hub matches on names.
    for (final profile in profiles
        .where((p) => p.enabled && p.includeLive && !p.sportsOnly)) {
      final urls = profile.allEpgUrls;
      if (urls.isEmpty) continue;
      final knownChannelIds = knownChannelIdsFor(profile.id);
      final knownChannelNames = knownChannelNamesFor(profile.id);
      for (final url in urls) {
        sources.add(EpgSource(
          url: url,
          knownChannelIds: knownChannelIds,
          knownChannelNames: knownChannelNames,
          headers: profile.requestHeaders,
        ));
      }
    }
    return sources;
  }

  Set<String> supplementaryGuideSelection() {
    final saved = _storage.getSupplementaryGuideSelection();
    if (saved != null) return saved;
    final selected = <String>{};
    for (final channel in visibleChannels(category: 'tv')) {
      if (channel.epgId.startsWith(thaiEpgPrefix)) selected.add('th');
      for (final source in guideEnrichmentSources) {
        if (channel.epgId.startsWith(source.prefix)) {
          selected.add(source.country);
        }
      }
    }
    return selected;
  }

  /// Called after the primary guide is committed, so only genuine gaps are
  /// requested. No download for a source with no candidate channels.
  Future<List<EpgSource>> supplementaryGuideSources(EpgService epg) async {
    final selected = supplementaryGuideSelection();
    if (_storage.getSupplementaryGuideSelection() == null) {
      await _storage.setSupplementaryGuideSelection(selected);
    }
    if (selected.isNotEmpty) {
      await applyGuideEnrichment(epg,
          allowedSources: selected, primaryOnly: true);
    }
    final sources = <EpgSource>[];
    final custom =
        _storage.getCustomGuideSources().where((s) => s.enabled).toList();
    if (custom.isNotEmpty) {
      final channels = visibleLiveChannels;
      for (final source in custom) {
        final ids = <String>{};
        for (final channel in channels) {
          if (channel.epgId.startsWith(source.prefix)) {
            ids.add(channel.epgId);
          } else if (channel.epgIdOverride == null &&
              !epg.hasPrograms(channel.epgId)) {
            final providerId = channel.epgKey ?? channel.rawId;
            ids.add('${source.prefix}${providerId.trim().toLowerCase()}');
          }
        }
        // Never let an empty ID filter turn into a whole-feed import.
        if (ids.isNotEmpty) {
          sources.add(EpgSource(url: source.sourceUrl, knownChannelIds: ids));
        }
      }
    }
    if (selected.contains('th')) {
      await tidyThaiChannels();
      final ids = thaiGuideCandidates(epg);
      if (ids.isNotEmpty) {
        sources.add(EpgSource(url: thaiEpgSourceUrl, knownChannelIds: ids));
      }
    }
    for (final source in guideEnrichmentSources) {
      if (!selected.contains(source.country)) continue;
      final ids = guideEnrichmentCandidates(epg, source);
      if (ids.isNotEmpty) {
        sources.add(EpgSource(url: source.url, knownChannelIds: ids));
      }
    }
    return sources;
  }

  Future<void> finishSupplementaryGuides(EpgService epg) async {
    await _applyCustomGuides(epg);
    final selected = supplementaryGuideSelection();
    if (selected.isEmpty) return;
    await applyGuideEnrichment(epg, allowedSources: selected);
    if (selected.contains('th')) await applyThaiGuide(epg);
  }

  Future<void> _applyCustomGuides(EpgService epg) async {
    final sources =
        _storage.getCustomGuideSources().where((s) => s.enabled).toList();
    if (sources.isEmpty) return;
    for (final session in _enabledSessionsSorted) {
      final changes = <String, String>{};
      for (final channel
          in visibleChannels(playlistId: session.profile.id, category: 'tv')) {
        if (channel.epgIdOverride != null || epg.hasPrograms(channel.epgId)) {
          continue;
        }
        for (final source in sources) {
          final providerId = channel.epgKey ?? channel.rawId;
          final id = '${source.prefix}${providerId.trim().toLowerCase()}';
          final now = epg.getCurrentProgram(id);
          if (now == null || !now.isNowPlaying(DateTime.now())) continue;
          changes[channel.rawId] = id;
          break;
        }
      }
      await session.setEpgIdOverridesBulk(changes);
    }
  }

  Set<String> guideEnrichmentCandidates(
      EpgService epg, GuideEnrichmentSource source) {
    final ids = <String>{};
    for (final channel in visibleChannels(category: 'tv')) {
      // Keep earlier assignments: stale-row cleanup must not erase them when
      // this setup pass adds another channel from the same source.
      if (channel.epgId.startsWith(source.prefix)) {
        ids.add(channel.epgId);
      } else if (channel.epgIdOverride == null &&
          !epg.hasPrograms(channel.epgId)) {
        final match = guideEnrichmentMatch(channel);
        if (match?.country == source.country && match?.supplementalId != null) {
          ids.add(match!.supplementalId!);
        }
      }
    }
    return ids;
  }

  /// Never replaces a working/manual assignment. One batch per playlist.
  Future<int> applyGuideEnrichment(EpgService epg,
      {Set<String>? allowedSources, bool primaryOnly = false}) async {
    var count = 0;
    bool usable(String id) {
      final p = epg.getCurrentProgram(id);
      return p != null &&
          p.isNowPlaying(DateTime.now()) &&
          !const {
            'no data',
            'no information',
            'no title',
            'channel no longer available'
          }.contains(p.title.trim().toLowerCase());
    }

    for (final session in _enabledSessionsSorted) {
      final changes = <String, String>{};
      for (final channel
          in visibleChannels(playlistId: session.profile.id, category: 'tv')) {
        if (channel.epgIdOverride != null || epg.hasPrograms(channel.epgId)) {
          continue;
        }
        final match = guideEnrichmentMatch(channel);
        if (match == null ||
            (allowedSources != null &&
                !allowedSources.contains(match.country))) {
          continue;
        }
        final id = usable(match.primaryId)
            ? match.primaryId
            : (primaryOnly ? null : match.supplementalId);
        if (id != null && usable(id)) changes[channel.rawId] = id;
      }
      await session.setEpgIdOverridesBulk(changes);
      count += changes.length;
    }
    return count;
  }

  Future<int> tidyThaiChannels() async {
    var count = 0;
    for (final session in _enabledSessionsSorted) {
      count += await session.hideNonThaiEntries();
    }
    return count;
  }

  Set<String> thaiGuideCandidates(EpgService epg) {
    final ids = <String>{};
    for (final channel in visibleChannels(category: 'tv')) {
      if (channel.epgId.startsWith(thaiEpgPrefix)) {
        ids.add(channel.epgId);
      } else if (channel.epgIdOverride == null &&
          !epg.hasPrograms(channel.epgId)) {
        final id = thaiEpgCandidate(channel);
        if (id != null) ids.add(id);
      }
    }
    return ids;
  }

  /// One bulk write per playlist; only downloaded, current listings can be
  /// assigned. Existing assignments and working primary data take priority.
  Future<int> applyThaiGuide(EpgService epg) async {
    var count = 0;
    for (final session in _enabledSessionsSorted) {
      final changes = <String, String>{};
      for (final channel
          in visibleChannels(playlistId: session.profile.id, category: 'tv')) {
        if (channel.epgIdOverride != null || epg.hasPrograms(channel.epgId)) {
          continue;
        }
        final id = thaiEpgCandidate(channel);
        if (id == null) continue;
        final current = epg.getCurrentProgram(id);
        if (current == null ||
            !current.isNowPlaying(DateTime.now()) ||
            const {'no data', 'no information', 'no title'}
                .contains(current.title.toLowerCase())) {
          continue;
        }
        changes[channel.rawId] = id;
      }
      await session.setEpgIdOverridesBulk(changes);
      count += changes.length;
    }
    return count;
  }

  /// Every hidden channel across [playlistId] — used by the "Hidden
  /// channels" section in Group Management to list and unhide them.
  /// Resolved against [visibleChannels]-bypassing raw lists (`liveChannels`
  /// /`channels`) since the whole point is finding entries that
  /// `visibleChannels` itself would now filter out.
  List<Channel> hiddenChannelsFor(String playlistId) {
    final session = _sessionFor(playlistId);
    if (session == null) return const [];
    final rawIds = session.hiddenChannels;
    if (rawIds.isEmpty) return const [];
    final all = session.hasCatalog ? session.liveChannels : session.channels;
    return all.where((c) => rawIds.contains(c.rawId)).toList();
  }

  Set<String> favoritedGroupsFor(String playlistId) =>
      _sessionFor(playlistId)?.favoritedGroups ?? {};

  /// Every whole-favorited group's title across every enabled playlist —
  /// used by the sidebar's own "Favorites" group-title list. Same-named
  /// groups from two different playlists collapse into one entry here;
  /// an accepted, minor edge case (this feeds a display-only title list,
  /// not the actual channel lookup, which stays correctly scoped per
  /// playlist via `visibleChannels`).
  Set<String> get allFavoritedGroupTitles =>
      _enabledSessionsSorted.expand((s) => s.favoritedGroups).toSet();

  Future<void> ensureLibraryCategories({bool refresh = false}) async {
    await whenRestored;
    Object? failure;
    for (final session in _enabledSessionsSorted.where((s) => s.hasCatalog)) {
      try {
        await session.ensureLibraryCategories(refresh: refresh);
      } catch (e) {
        failure = e;
      }
    }
    if (failure != null) throw failure;
  }

  Future<void> loadLibraryCategory(String playlistId, String name, String type,
          {bool refresh = false}) =>
      _sessionFor(playlistId)
          ?.loadLibraryCategory(name, type, refresh: refresh) ??
      Future.value();

  /// Search the full saved library for this content type, independent of the
  /// currently browsed category. The current viewer's visible groups also
  /// exclude disabled playlists and content types before SQL pagination.
  Future<LibraryPage> searchLibraryPage(String query,
          {required bool series,
          LibrarySort sort = LibrarySort.provider,
          int offset = 0,
          int limit = 60}) =>
      _catalogDb.searchLibraryPage(
          groups: (series ? seriesGroups : vodGroups)
              .where((group) => !group.isHidden)
              .map((group) =>
                  (playlistId: group.playlistId, title: group.title)),
          series: series,
          query: query,
          sort: sort,
          offset: offset,
          limit: limit);

  Future<void> ensureCategoryLoaded(
          String playlistId, String categoryName, String tabCategory) =>
      _sessionFor(playlistId)
          ?.ensureCategoryLoaded(categoryName, tabCategory) ??
      Future.value();

  Future<void> ensureCategoriesLoaded(String playlistId,
          Iterable<String> categoryNames, String tabCategory) =>
      _sessionFor(playlistId)
          ?.ensureCategoriesLoaded(categoryNames, tabCategory) ??
      Future.value();

  List<Channel> visibleChannels(
      {String? playlistId, String? groupTitle, required String category}) {
    if (playlistId != null) {
      return _sessionFor(playlistId)
              ?.visibleChannels(groupTitle: groupTitle, category: category) ??
          const [];
    }
    final merged = mergedChannels(groupTitle: groupTitle, category: category);
    if (category != 'tv' || merged.length < 2) return merged;
    // One guide row per station, in merged order, in the group of the member
    // that represents it. Per-playlist browse above stays uncollapsed, so
    // "show me this provider's channels" remains truthful.
    return collapseStationRows(
      merged: merged,
      stationOfChannel: _stationIdsOfChannels,
      rowChannelOfStation: _stationRows(),
    );
  }

  /// The merged list before stations collapse. Protected so a harness that
  /// supplies its own catalogue overrides this one place and still exercises
  /// the collapse, split and failover rules. Nothing in the app calls it
  /// directly: [visibleChannels] is the public view.
  @protected
  List<Channel> mergedChannels(
          {String? groupTitle, required String category}) =>
      _enabledSessionsSorted
          .where((s) => category != 'tv' || !s.profile.sportsOnly)
          .expand((s) =>
              s.visibleChannels(groupTitle: groupTitle, category: category))
          .toList();

  List<XtreamSeries> visibleSeries({String? playlistId, String? categoryName}) {
    if (playlistId != null) {
      return _sessionFor(playlistId)?.visibleSeries(categoryName) ?? const [];
    }
    return _enabledSessionsSorted
        .expand((s) => s.visibleSeries(categoryName))
        .toList();
  }

  /// `CatalogDatabase.searchVod`/`searchSeries` wrapped here because that
  /// class has no concept of "hidden" at all — unlike [visibleChannels]/
  /// [visibleSeries] above (built from each session's own in-memory lists,
  /// already hidden-group-filtered), a direct SQL search sees every row
  /// regardless of visibility. [SearchScreen] calls these instead of
  /// `CatalogDatabase`'s methods directly, so a restricted viewer's search
  /// results can't surface a hidden category's titles. A restricted viewer
  /// queries a wider pool first, since most of it can get filtered out
  /// before [limit] is reached — same reasoning as [whatsNewVod]'s own
  /// over-fetch, just a smaller multiplier since this is an interactive,
  /// on-demand search, not a background job with time to spare.
  Future<List<Channel>> searchVisibleVod(String query, List<String> playlistIds,
      {int limit = 200}) async {
    final wider = limit;
    final rows = await _catalogDb.searchVod(query, playlistIds, limit: wider);
    return rows
        .where((c) => !_isHiddenForActiveViewer(
            c.playlistId, c.group, Channel.isLiveId(c.rawId) ? 'tv' : 'vod'))
        .take(limit)
        .toList();
  }

  Future<List<XtreamSeries>> searchVisibleSeries(
      String query, List<String> playlistIds,
      {int limit = 200}) async {
    final wider = limit;
    final rows =
        await _catalogDb.searchSeries(query, playlistIds, limit: wider);
    return rows
        .where((s) =>
            !_isHiddenForActiveViewer(s.playlistId, s.categoryId, 'series'))
        .take(limit)
        .toList();
  }

  /// Guide filter ids for one playlist. Use Channel.epgId, which includes overrides, rather
  /// than the playlist-prefixed composite id.
  Set<String> knownChannelIdsFor(String playlistId) {
    final session = _sessionFor(playlistId);
    if (session == null) return const {};
    // Skip hidden channels and groups when retaining guide data to reduce parsing and memory
    // use.
    return (session.hasCatalog ? session.liveChannels : session.channels)
        .where((c) =>
            !session.hiddenGroups.contains(c.group) &&
            !session.hiddenChannels.contains(c.rawId))
        .expand((c) sync* {
      yield c.epgId;
      // Keep a small set of audited alternate IDs from this same guide.
      // They can repair gaps later without a second guide download.
      if (c.epgIdOverride == null) {
        final match = guideEnrichmentMatch(c);
        if (match != null) yield match.primaryId;
      }
    }).toSet();
  }

  /// Guide filter names for one playlist, as [canonicalChannelKey] values.
  /// Several guides per playlist are normal, and a second feed rarely reuses
  /// the M3U's own tvg-ids; keeping rows whose display name matches one of
  /// these is what lets those listings be paired with the channel by name.
  Set<String> knownChannelNamesFor(String playlistId) {
    final session = _sessionFor(playlistId);
    if (session == null) return const {};
    return (session.hasCatalog ? session.liveChannels : session.channels)
        .where((c) =>
            !session.hiddenGroups.contains(c.group) &&
            !session.hiddenChannels.contains(c.rawId))
        .map((c) => canonicalChannelKey(c.name))
        .where((key) => key.isNotEmpty)
        .toSet();
  }

  /// Ensures every enabled Xtream playlist's live channel list is loaded —
  /// see `PlaylistSession.ensureLiveChannelsLoaded`'s doc comment for why
  /// this is lazy per playlist. Safe to call unconditionally on every
  /// build; no-ops for anything already loaded.
  Future<void>? _liveLoadFuture;
  Future<void> ensureLiveChannelsLoaded() => _liveLoadFuture ??=
      _ensureLiveChannelsLoaded().whenComplete(() => _liveLoadFuture = null);

  Future<void> _ensureLiveChannelsLoaded() async {
    // Wait for each session's API/category setup before requesting its live
    // list. Rebuilds share the same pending future, including during restore.
    await whenRestored;
    await Future.wait(
        _enabledSessionsSorted.map((s) => s.ensureLiveChannelsLoaded()));
  }

  // --- Favorites (per viewer — see `applyActiveViewer`) ----------------------

  /// A restricted viewer's hidden-but-previously-favorited channel/series
  /// shouldn't still show up in Favorites just because it was favorited
  /// before its group got hidden (by them or by whoever set up their
  /// profile) — every favorite getter below filters through this. Uses the
  /// session's already-computed [PlaylistSession.hiddenGroups] (the
  /// blocklist-or-allowlist result — see that field's own doc comment),
  /// not a second hidden-groups lookup of its own.
  bool _isHiddenForActiveViewer(String playlistId, String group,
          [String type = 'tv']) =>
      _sessionFor(playlistId)?.isGroupHidden(group, type) ?? false;

  List<Channel> get favoriteChannels => _enabledSessionsSorted
          .expand((s) => s.hasCatalog
              ? [...s.liveChannels, ...s.allCachedVod]
              : s.channels)
          .where((c) {
        if (_isHiddenForActiveViewer(
            c.playlistId, c.group, Channel.isLiveId(c.rawId) ? 'tv' : 'vod')) {
          return false;
        }
        final favoritedGroups = _sessionFor(c.playlistId)?.favoritedGroups;
        return c.isFavorite || (favoritedGroups?.contains(c.group) ?? false);
      }).toList();

  /// The TV tab's Favorites list: starred live channels plus every
  /// channel of a favorited live group, per playlist in order (starred
  /// first within each playlist).
  List<Channel> get favoriteLiveChannelsWithGroups => collapseStationRows(
        merged: _favoriteLiveWithGroups,
        stationOfChannel: _stationIdsOfChannels,
        rowChannelOfStation: _stationRows(),
      );

  List<Channel> get _favoriteLiveWithGroups =>
      _enabledSessionsSorted.expand((s) {
        final live = s.hasCatalog
            ? s.liveChannels
            : s.channels.where((c) => _classifyGroupPublic(c.group) == 'tv');
        final visible = live
            .where((c) => !_isHiddenForActiveViewer(c.playlistId, c.group,
                Channel.isLiveId(c.rawId) ? 'tv' : 'vod'))
            .toList();
        final starred = visible.where((c) => c.isFavorite).toList();
        final starredIds = {for (final c in starred) c.id};
        return [
          ...starred,
          ...visible.where((c) =>
              !starredIds.contains(c.id) &&
              s.favoritedGroups.contains(c.group)),
        ];
      }).toList();

  List<Channel> get favoriteLiveChannels => _enabledSessionsSorted
      .expand((s) => s.hasCatalog
          ? s.liveChannels.where((c) => c.isFavorite)
          : s.channels.where(
              (c) => c.isFavorite && _classifyGroupPublic(c.group) == 'tv'))
      .where((c) => !_isHiddenForActiveViewer(
          c.playlistId, c.group, Channel.isLiveId(c.rawId) ? 'tv' : 'vod'))
      .toList();

  List<Channel> get favoriteMovies => _enabledSessionsSorted
      .expand((s) => (s.hasCatalog
          ? s.allCachedVod
          : s.channels.where((c) => _classifyGroupPublic(c.group) == 'vod')))
      .where((c) =>
          c.isFavorite &&
          !_isHiddenForActiveViewer(
              c.playlistId, c.group, Channel.isLiveId(c.rawId) ? 'tv' : 'vod'))
      .toList();

  List<XtreamSeries> get favoriteSeries => _enabledSessionsSorted
      .where((s) => s.hasCatalog)
      .expand((s) => s.allCachedSeries)
      .where((s) =>
          s.isFavorite &&
          !_isHiddenForActiveViewer(s.playlistId, s.categoryId, 'series'))
      .toList();

  List<Channel> get favoriteShowChannels => _enabledSessionsSorted
      .where((s) => !s.hasCatalog)
      .expand((s) => s.channels)
      .where((c) =>
          c.isFavorite &&
          _classifyGroupPublic(c.group) == 'series' &&
          !_isHiddenForActiveViewer(
              c.playlistId, c.group, Channel.isLiveId(c.rawId) ? 'tv' : 'vod'))
      .toList();

  /// Same classification `PlaylistSession._classifyGroup` uses — needed
  /// here too since the merged favorite getters above operate across
  /// sessions, not from inside one.
  String _classifyGroupPublic(String title) {
    return 'tv';
  }

  Future<void> toggleFavorite(Channel channel) async {
    if (Channel.isLiveId(channel.rawId)) {
      _toggleStationFavorite(channel);
    } else {
      channel.isFavorite = !channel.isFavorite;
      if (channel.isFavorite) {
        _favoriteIds.add(channel.id);
      } else {
        _favoriteIds.remove(channel.id);
      }
    }
    await _storage.setFavorites(_favoriteIds);
    // Only while Main is active — downgrade insurance, not the source of
    // truth (see `CatalogDatabase.isVodFavorite`'s doc comment). Writing
    // this for a *non-Main* viewer would make the column actively wrong
    // for everyone else, not just stale: a bare bit can't represent "is
    // this favorited" for more than one viewer at once. Harmless no-op for
    // a live/M3U channel either way (no matching row in the database).
    // A live channel has no `vod_channels` row to write, so the live path skips
    // the database entirely.
    final live = Channel.isLiveId(channel.rawId);
    if (!live && _storage.getActiveViewerId() == AppConstants.mainViewerId) {
      await _catalogDb.setVodFavorite(channel.id, channel.isFavorite);
    }
    if (live) {
      notifyListeners();
    } else {
      notifyLibraryChanged();
    }
  }

  /// A guide row is a station, so starring it stars the station rather than
  /// one feed: every member's id is recorded, which is also what keeps the row
  /// starred when it hands over to another member. Un-starring clears every
  /// member for the same reason — otherwise the star would come straight back
  /// from a sibling that was starred before.
  void _toggleStationFavorite(Channel channel) {
    final station = stationForChannel(channel);
    if (station == null || !station.isStation) {
      channel.isFavorite = !channel.isFavorite;
      if (channel.isFavorite) {
        _favoriteIds.add(channel.id);
      } else {
        _favoriteIds.remove(channel.id);
      }
      return;
    }
    final byId = _liveChannelsById;
    final members = <Channel>[channel];
    for (final member in station.members) {
      final memberChannel = byId[member.channelId];
      if (memberChannel != null && memberChannel.id != channel.id) {
        members.add(memberChannel);
      }
    }
    final starred = members.any((member) => _favoriteIds.contains(member.id));
    for (final member in members) {
      member.isFavorite = !starred;
      if (starred) {
        _favoriteIds.remove(member.id);
      } else {
        _favoriteIds.add(member.id);
      }
    }
  }

  bool isSeriesFavorited(String seriesId) =>
      _favoriteSeriesIds.contains(seriesId);

  /// The composite-id equivalent of [isSeriesFavorited] — used by
  /// `PlaybackService.reloadForViewer` to re-stamp `isFavorite` on its own
  /// recently-played list after a viewer switch, without needing to search
  /// every session's own channel lists for a match.
  bool isChannelFavorited(String channelId) => _favoriteIds.contains(channelId);

  Future<void> toggleSeriesFavorite(XtreamSeries series) async {
    series.isFavorite = !series.isFavorite;
    if (series.isFavorite) {
      _favoriteSeriesIds.add(series.id);
    } else {
      _favoriteSeriesIds.remove(series.id);
    }
    await _storage.setFavoriteSeries(_favoriteSeriesIds);
    // See the matching comment in toggleFavorite above.
    if (_storage.getActiveViewerId() == AppConstants.mainViewerId) {
      await _catalogDb.setSeriesFavorite(series.id, series.isFavorite);
    }
    notifyLibraryChanged();
  }

  /// Hold on a tab's Favorites entry: empties that tab's Favorites for the
  /// active viewer — its starred items and its favorited groups (the
  /// Favorites view shows both). [tab] is 'TV', 'Movies' or 'TV Shows';
  /// [groups] are the tab's favorited groups, from the screen that lists
  /// them. Movies/series not loaded yet are cleared by id prefix, so a
  /// starred title in an unopened category doesn't survive.
  Future<void> clearFavorites(
      String tab, Iterable<({String playlistId, String title})> groups) async {
    final enabled = _enabledSessionsSorted.map((s) => '${s.profile.id}::');
    bool ofEnabled(String id) => enabled.any(id.startsWith);
    final channelIds = <String>{
      ...switch (tab) {
        'Movies' => favoriteMovies,
        'TV Shows' => favoriteShowChannels,
        _ => favoriteLiveChannels,
      }
          .map((c) => c.id),
      if (tab == 'Movies')
        ..._favoriteIds
            .where((id) => ofEnabled(id) && id.contains('::xt_vod_')),
      if (tab == 'TV Shows')
        ..._favoriteIds.where((id) => ofEnabled(id) && id.contains('::xt_ep_')),
    };
    final seriesIds = tab == 'TV Shows'
        ? {
            ...favoriteSeries.map((s) => s.id),
            ..._favoriteSeriesIds.where(ofEnabled),
          }
        : const <String>{};
    _favoriteIds.removeAll(channelIds);
    _favoriteSeriesIds.removeAll(seriesIds);
    await _storage.setFavorites(_favoriteIds);
    await _storage.setFavoriteSeries(_favoriteSeriesIds);
    // See the matching comment in toggleFavorite.
    if (_storage.getActiveViewerId() == AppConstants.mainViewerId) {
      for (final id in channelIds) {
        await _catalogDb.setVodFavorite(id, false);
      }
      for (final id in seriesIds) {
        await _catalogDb.setSeriesFavorite(id, false);
      }
    }
    for (final g in groups) {
      await _sessionFor(g.playlistId)?.setGroupFavorited(g.title, false);
    }
    // Every loaded copy, not just the ones listed above.
    for (final session in _sessions) {
      session.restampFavorites();
    }
    notifyListeners();
  }

  Future<void> toggleGroupHidden(String playlistId, String groupTitle) async {
    final first = _sessionFor(playlistId);
    if (first != null && playlistId != allPlaylistsGroupId) {
      await first.toggleGroupHidden(groupTitle);
      return;
    }
    for (final id in _groupCarriers(playlistId, groupTitle, 'tv')) {
      await _sessionFor(id)?.toggleGroupHidden(groupTitle);
    }
  }

  Future<void> setGroupHidden(String playlistId, String groupTitle, bool hidden,
      {bool loadImmediately = true, String type = 'tv'}) async {
    final first = _sessionFor(playlistId);
    if (first != null && playlistId != allPlaylistsGroupId) {
      await first.setGroupHidden(groupTitle, hidden,
          loadImmediately: loadImmediately, type: type);
      return;
    }
    for (final id in _groupCarriers(playlistId, groupTitle, type)) {
      await _sessionFor(id)?.setGroupHidden(groupTitle, hidden,
          loadImmediately: loadImmediately, type: type);
    }
  }

  Future<void> setGroupsHidden(
          String playlistId, Iterable<String> groupTitles, bool hidden,
          {bool loadImmediately = true, String type = 'tv'}) =>
      _sessionFor(playlistId)?.setGroupsHidden(groupTitles, hidden,
          loadImmediately: loadImmediately, type: type) ??
      Future.value();

  Future<void> setGroupFavorited(
      String playlistId, String title, bool favorited) async {
    final first = _sessionFor(playlistId);
    if (first != null && playlistId != allPlaylistsGroupId) {
      await first.setGroupFavorited(title, favorited);
      return;
    }
    for (final id in _groupCarriers(playlistId, title, 'tv')) {
      await _sessionFor(id)?.setGroupFavorited(title, favorited);
    }
  }

  /// See [PlaylistSession.moveGroup].
  ///
  /// A merged row moves in every playlist that carries the title, so the order
  /// a viewer sets is the order they see whichever playlist supplies the row.
  Future<int?> moveGroup(
      String playlistId, String type, String title, int delta,
      {List<String>? shown}) async {
    final first = _sessionFor(playlistId);
    if (first != null && playlistId != allPlaylistsGroupId) {
      return first.moveGroup(type, title, delta, shown: shown);
    }
    int? result;
    for (final id in _groupCarriers(playlistId, title, type)) {
      result = await _sessionFor(id)?.moveGroup(type, title, delta);
    }
    return result;
  }

  // --- Full catalog sync ------------------------------------------------

  /// True if *any* enabled Xtream playlist is due for a full sync — see
  /// `PlaylistSession.needsFullSync`. main.dart checks this once at
  /// startup to decide whether to block behind [runFullCatalogSync].
  bool needsFullSync() => _enabledSessionsSorted.any((s) => s.needsFullSync());

  /// Whether this playlist's content is older than its own "Update content
  /// every" interval ([PlaylistProfile.syncFrequency]).
  ///
  /// A catalogue playlist answers through [PlaylistSession.needsFullSync],
  /// which also respects the on-demand switch. An M3U playlist has no
  /// catalogue to page through, so its last successful re-fetch is the whole
  /// story — see [PlaylistSession.loadFromUrl], which records it.
  bool isContentStale(PlaylistProfile profile) {
    final session = _sessionFor(profile.id);
    if (session != null && session.hasCatalog) return session.needsFullSync();
    final last = _storage.getLastFullSyncAt(profile.id);
    if (last == null) return true;
    return DateTime.now().difference(last) > profile.syncFrequency;
  }

  /// Re-fetches every enabled playlist whose content has gone stale on its own
  /// schedule, in the background: no prompt, no blocking screen, and the app
  /// stays usable throughout.
  ///
  /// Sequential rather than concurrent: several playlists re-fetching at once
  /// turns a quiet launch into a burst a provider can rate-limit, and the last
  /// one would not finish any sooner. A failure leaves that playlist's cached
  /// content and timestamp alone, so it is simply retried next launch.
  Future<void> refreshStalePlaylists() async {
    // The saved profiles, not the live sessions: this runs from bootstrap and
    // must not depend on a playlist having been restored yet.
    for (final profile in _storage.getPlaylists()) {
      if (!profile.enabled) continue;
      // "Update at startup" is the old device-wide switch, now owned by the one
      // playlist that wants a launch download; everyone else follows their own
      // interval.
      final atLaunch = profile.refreshAtStartup;
      if (!atLaunch && !isContentStale(profile)) continue;
      try {
        final session = _sessionFor(profile.id);
        // A launch refresh is the channel list only, which is what that switch
        // always did. The interval refresh is the one that may run the whole
        // catalogue walk.
        if (!atLaunch && session != null && session.hasCatalog) {
          await session.runFullCatalogSync();
        } else {
          await loadPlaylist(profile.id);
        }
        // The probe compares against this: without it a launch would leave the
        // fingerprint holding the pre-download value and fetch a second time
        // moments later, having just downloaded the same content.
        final after = await probeFingerprint(profile);
        if (after != null) {
          await _storage.setContentSignature(profile.id, after);
        }
        // The tick asks the same question the launch pass just answered.
        await _storage.setLastLiveRefreshAt(profile.id, DateTime.now());
      } catch (e) {
        debugPrint('Scheduled playlist update failed: ${e.runtimeType}');
      }
    }
  }

  // --- Mid-session channel refresh ---------------------------------------

  bool _refreshingChannels = false;

  /// Fetches one playlist's channel list without taking the screen.
  ///
  /// Deliberately not [loadPlaylist]: that marks the session as the foreground
  /// one, which paints the "Updating content" overlay. A refresh the viewer did
  /// not ask for must never interrupt what is on screen.
  Future<bool> refreshChannelsInBackground(PlaylistProfile profile) async {
    final session = _sessionFor(profile.id);
    if (session == null || session.isLoading) return false;
    try {
      if (session.hasCatalog) {
        await session.loadFromCatalog();
      } else {
        final url = session.profile.m3uUrl;
        if (url == null || url.isEmpty) return false;
        await session.loadFromUrl(url);
      }
      notifyListeners();
      await _storage.setLastLiveRefreshAt(profile.id, DateTime.now());
      return true;
    } catch (e) {
      debugPrint('Channel refresh failed: ${e.runtimeType}');
      return false;
    }
  }

  /// Refreshes the channels of each playlist whose own interval has come due,
  /// while the app stays open.
  ///
  /// [refreshStalePlaylists] runs at launch only, so an app that is never
  /// closed never re-syncs — the interval quietly means "next time you
  /// restart", which on a phone is days. This is the other half, and it never
  /// walks a movie or series catalogue: that stays with the launch pass, so a
  /// background tick cannot turn into the blocking update screen.
  Future<void> refreshLiveChannelsIfDue() async {
    if (_refreshingChannels || (playbackBusy?.call() ?? false)) return;
    _refreshingChannels = true;
    try {
      final now = DateTime.now();
      for (final profile in _storage.getPlaylists()) {
        if (playbackBusy?.call() ?? false) return;
        if (!profile.enabled) continue;
        final last = _storage.getLastLiveRefreshAt(profile.id);
        if (last != null && now.difference(last) < profile.syncFrequency) {
          continue;
        }
        await refreshChannelsInBackground(profile);
      }
    } finally {
      _refreshingChannels = false;
    }
  }

  // --- Cheap change probe -------------------------------------------------

  bool _probing = false;

  /// Whether a channel or title plays now (main.dart: PlaybackService): the
  /// content probe waits for the next check then, so a provider list swap
  /// cannot stutter the stream on screen.
  bool Function()? playbackBusy;

  /// What the provider currently serves, for [probeForContentChanges]. Split
  /// out so tests can answer without a network, the way [loadPlaylist] is.
  @visibleForTesting
  Future<String?> probeFingerprint(PlaylistProfile profile) async {
    final session = _sessionFor(profile.id);
    if (session != null) return session.contentFingerprint();
    // No session yet: an M3U playlist needs nothing but its URL, so a launch
    // can still check it before the sessions are restored.
    final url = profile.m3uUrl;
    if (profile.mode == 'm3u' && url != null && url.isNotEmpty) {
      return M3uParser.headFingerprint(url, headers: profile.requestHeaders);
    }
    return null;
  }

  /// Notices a provider-side change between scheduled downloads, without
  /// downloading anything to find out.
  ///
  /// The interval alone leaves a gap this closes: a playlist synced at 06:00 on
  /// a 12-hour schedule does not see a category the provider adds at 09:30
  /// until the evening. The probe asks the cheapest question each transport
  /// allows — a HEAD for an M3U file, the live category list for a catalogue —
  /// and only a changed answer turns into the same silent refresh the schedule
  /// runs. A panel that answers no validators (or refuses HEAD) returns null,
  /// and then the interval is back to being the only trigger.
  Future<void> probeForContentChanges() async {
    if (_probing || (playbackBusy?.call() ?? false)) return;
    _probing = true;
    try {
      final now = DateTime.now();
      for (final profile in _storage.getPlaylists()) {
        if (playbackBusy?.call() ?? false) return;
        if (!profile.enabled) continue;
        final current = _sessionFor(profile.id);
        // A download already under way will record its own timestamp.
        if (current != null && current.isLoading) continue;
        // Already due for an update: the schedule's job, and a probe would only
        // pull that download forward by minutes.
        if (isContentStale(profile)) continue;
        final checkedAt = _storage.getLastContentCheck(profile.id);
        if (checkedAt != null &&
            now.difference(checkedAt) < AppConstants.playlistProbeInterval) {
          continue;
        }
        // Recorded before asking, so a provider that is slow to answer cannot
        // be asked again on every resume.
        await _storage.setLastContentCheck(profile.id, now);
        // A catalogue playlist has no file to HEAD. Its own session asks one
        // category instead, which is the cheapest question that can see a
        // channel the provider added during the day.
        if (profile.hasCatalog) {
          await probeCataloguePlaylist(profile);
          continue;
        }
        final fingerprint = await probeFingerprint(profile);
        if (fingerprint == null) continue;
        final known = _storage.getContentSignature(profile.id);
        if (known == fingerprint) continue;
        // Stored before downloading: a failed update must not be retried every
        // twenty minutes, and the next scheduled sync picks it up anyway.
        await _storage.setContentSignature(profile.id, fingerprint);
        // The first probe of an install from before this existed records what
        // is already there instead of downloading it a second time.
        if (known == null) continue;
        try {
          final session = _sessionFor(profile.id);
          if (session != null && session.hasCatalog) {
            await session.runFullCatalogSync();
          } else {
            await loadPlaylist(profile.id);
          }
          // The download changed the answer; compare against what the app now
          // holds on the next probe rather than re-triggering this one.
          final after = await probeFingerprint(profile);
          if (after != null) {
            await _storage.setContentSignature(profile.id, after);
          }
        } catch (e) {
          debugPrint('Playlist update after a change probe failed: '
              '${e.runtimeType}');
        }
      }
    } finally {
      _probing = false;
    }
  }

  /// One catalogue playlist's cheap check.
  ///
  /// M3U asks HTTP for the file's size; a panel has no such answer, so the
  /// session asks it about a single live category instead (see
  /// [PlaylistSession.probeLiveCategory]). A category list that moved — a
  /// category added, removed or renamed — is not something one category's
  /// channels can fix, so that case fetches the live list the ordinary way.
  /// Returns whether the app's channels changed.
  @visibleForTesting
  Future<bool> probeCataloguePlaylist(PlaylistProfile profile) async {
    final session = _sessionFor(profile.id);
    if (session == null || !session.hasCatalog) return false;
    try {
      final result = await session.probeLiveCategory();
      if (result == null) return false;
      if (result.categoriesChanged) {
        await loadPlaylist(profile.id);
        return true;
      }
      return result.changed;
    } catch (e) {
      debugPrint('Catalogue probe failed: ${e.runtimeType}');
      return false;
    }
  }

  /// Runs every enabled Xtream playlist's full sync in turn (not in
  /// parallel — the blocking "Updating Content" screen shows one
  /// playlist's progress at a time via [_foregroundSession], which would
  /// be meaningless if several ran concurrently). Used by both the
  /// automatic launch-time sync (main.dart, gated by [needsFullSync]) and
  /// manual updates. An optional playlist ID restricts the refresh to that
  /// enabled playlist; manual refreshes do not depend on cache age.
  Future<void> runFullCatalogSync({String? playlistId}) async {
    for (final session in _enabledSessionsSorted.where((s) =>
        s.hasCatalog && (playlistId == null || s.profile.id == playlistId))) {
      _foregroundSession = session;
      notifyListeners();
      await session.runFullCatalogSync();
    }
  }

  Future<void> warmAllCategories(String playlistId) =>
      _sessionFor(playlistId)?.warmAllCategories() ?? Future.value();

  /// Whether any playlist currently has category fetches in flight —
  /// used by startup to hold the heaviest work (opening a video decoder,
  /// parsing EPG) until the catalog has gone quiet, rather than running
  /// both at once. See `main.dart`'s `_bootstrap`.
  bool get isLoadingCategories =>
      _sessions.any((s) => s.loadingCategoryNames.isNotEmpty);

  // --- Series / VOD detail --------------------------------------------------

  Future<SeriesEpisodesResult> loadSeriesEpisodes(XtreamSeries series,
      {bool plotOnly = false}) {
    final session = _sessionFor(series.playlistId);
    if (session == null) {
      return Future.value(
          (episodes: <int, List<Channel>>{}, plot: null, details: null));
    }
    return session
        .loadSeriesEpisodes(series, plotOnly: plotOnly)
        .then((result) {
      // get_series_info's fanart — the hero/carousel backdrop for this
      // show from now on, persisted so it isn't refetched next launch.
      _stampSeriesImages(series, result.details);
      return result;
    });
  }

  /// Movie plot/description, fetched on demand when [MovieDetailScreen]
  /// opens for one title. [channel.rawId] still carries its `xt_vod_`
  /// prefix (see `Channel.rawId`'s doc comment) — stripped here before
  /// the raw stream id reaches the API call.
  Future<String?> getVodDescription(Channel channel) async =>
      (await getVodDetails(channel)).plot;

  /// The whole `get_vod_info` result for one movie — at most one request
  /// per title per session (cached in memory, like the plot). The same
  /// response carries the provider's HD art (cover_big / backdrop_path):
  /// stamped onto [channel] and persisted, so the hero and the detail
  /// backdrop need neither a second fetch nor a TMDB key.
  Future<VodDetails> getVodDetails(Channel channel) async {
    final cached = _vodDetailsCache[channel.id];
    if (cached != null) {
      _stampVodImages(channel);
      return cached;
    }
    final session = _sessionFor(channel.playlistId);
    if (session == null) return VodDetails.empty;
    final rawStreamId = channel.rawId.replaceFirst('xt_vod_', '');
    final info = await session.getVodInfo(rawStreamId);
    _vodDetailsCache[channel.id] = info;
    _descriptionCache[channel.id] = info.plot;
    _providerImages[channel.id] =
        (poster: info.posterUrl, backdrop: info.backdropUrl);
    _stampVodImages(channel);
    if (info.posterUrl != null || info.backdropUrl != null) {
      unawaited(_catalogDb.setVodProviderImages(channel.id,
          posterUrl: info.posterUrl, backdropUrl: info.backdropUrl));
    }
    return info;
  }

  /// Already-fetched [getVodDetails] result, or null — no request.
  VodDetails? peekVodDetails(String id) => _vodDetailsCache[id];

  final Map<String, VodDetails> _vodDetailsCache = {};

  /// Provider HD art seen this session, by Channel.id / XtreamSeries.id —
  /// lets a *different* object for the same title (What's New, search,
  /// Continue Watching build their own) pick it up from the description
  /// cache path without another request.
  final Map<String, ({String? poster, String? backdrop})> _providerImages = {};

  void _stampVodImages(Channel channel) {
    final images = _providerImages[channel.id];
    if (images == null) return;
    if (images.poster != null) channel.providerPosterUrl = images.poster;
    if (images.backdrop != null) channel.providerBackdropUrl = images.backdrop;
  }

  void _stampSeriesImages(XtreamSeries series, SeriesDetails? details) {
    final fromInfo = details?.firstBackdrop;
    if (fromInfo != null) {
      _providerImages[series.id] = (poster: null, backdrop: fromInfo);
      if (series.providerBackdropUrl != fromInfo) {
        series.providerBackdropUrl = fromInfo;
        unawaited(_catalogDb.setSeriesProviderBackdropUrl(series.id, fromInfo));
      }
      return;
    }
    final known = _providerImages[series.id]?.backdrop;
    if (known != null) series.providerBackdropUrl ??= known;
  }

  // --- Browse-hero description cache ---------------------------------------
  //
  // In-memory only, cleared on relaunch. Shared between the Movies/TV
  // Shows browse hero's dwell-fetch (see `TvHomeScreen._updateBrowseFocus`)
  // and MovieDetailScreen/SeriesDetailScreen — whichever hits a given
  // title first populates it, and both read through it, so opening a
  // detail screen after browsing past it (or vice versa) never repeats
  // the same network fetch. Keyed by Channel.id/XtreamSeries.id, which
  // can't collide with each other (different prefixes).

  final Map<String, String?> _descriptionCache = {};

  bool hasCachedDescription(String id) => _descriptionCache.containsKey(id);
  String? peekCachedDescription(String id) => _descriptionCache[id];
  void cacheDescription(String id, String? plot) =>
      _descriptionCache[id] = plot;

  /// Movies browse hero only — cache-first, at most one network hit per
  /// title per session (a confirmed "no plot" is cached as null too, so
  /// it isn't retried every time the same title is refocused).
  Future<String?> getHeroVodDescription(Channel channel) async {
    if (_descriptionCache.containsKey(channel.id)) {
      _stampVodImages(channel);
      return _descriptionCache[channel.id];
    }
    final plot = await getVodDescription(channel);
    _descriptionCache[channel.id] = plot;
    return plot;
  }

  /// TV Shows browse hero only — `plotOnly: true` skips building the
  /// episode map entirely, which the hero never needs.
  Future<String?> getHeroSeriesDescription(XtreamSeries series) async {
    if (_descriptionCache.containsKey(series.id)) {
      _stampSeriesImages(series, null);
      return _descriptionCache[series.id];
    }
    // Also stamps the get_series_info fanart (see loadSeriesEpisodes).
    final result = await loadSeriesEpisodes(series, plotOnly: true);
    _descriptionCache[series.id] = result.plot;
    return result.plot;
  }
}
