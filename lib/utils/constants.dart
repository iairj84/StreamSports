import 'package:flutter/material.dart';

import '../models/cyberpunk_palette.dart';

/// App-wide constants: display strings, theme seed, and the SharedPreferences
/// keys used by [StorageService]. Centralized here so key names never drift
/// between the services that read and write them.
class AppConstants {
  static const String appName = 'StreamSports';

  // Libraries load on demand; enabling tabs never starts a bulk catalogue sync.
  static const bool onDemandEnabled = true;

  /// In-app updates are wired to this project's own GitHub releases: the app
  /// downloads the newest published APK and hands it to Android's installer.
  static const bool updatesEnabled = true;

  /// `owner/repo` whose releases carry the installable APK. Override at build
  /// time with `--dart-define=UPDATE_REPO=owner/repo` for a different fork.
  static const String updateRepository = String.fromEnvironment(
    'UPDATE_REPO',
    defaultValue: 'iairj84/StreamSports',
  );

  /// The Sports tab's name. A brand: not translated.
  static const String sportsTabName = 'Sports';
  static const Color seedColor = Colors.deepPurple;

  /// Screen width above which "auto" layout mode switches to the TV UI.
  /// Real TVs/boxes routinely report >=1200 logical px in landscape;
  /// phones and even large tablets stay below it. Also used to decide
  /// whether the fullscreen player should touch orientation at all — see
  /// PlayerScreen's doc comment on why forcing portrait on a TV-sized
  /// screen is actively harmful, not just pointless.
  static const double tvLayoutWidthThreshold = 1200;

  /// Layout default for new installations. Specialised builds can override
  /// it with `--dart-define=DEFAULT_LAYOUT_MODE=tv`.
  static const String defaultLayoutMode =
      String.fromEnvironment('DEFAULT_LAYOUT_MODE', defaultValue: 'auto');

  /// Default guide presentation; existing stored preferences are migrated
  /// by StorageService where needed.
  static const String defaultGuideViewMode = 'timeline';

  // SharedPreferences keys.
  //
  // keyM3uUrl/keyEpgUrl/keyXtreamServer.../keyPlaylistMode/
  // keyPlaylistEnabled/the global keyHiddenGroups/keyFavoritedGroups/
  // keySyncFrequencyDays/keyLastFullSyncAt below are LEGACY —
  // pre-multi-playlist, single global scalars. Nothing writes them
  // anymore; they're read exactly once, by
  // PlaylistManager._migrateLegacySinglePlaylist, to build the one
  // PlaylistProfile an upgrading install starts with. Kept (not deleted)
  // as a cheap fallback during early rollout of that migration.
  static const String keyM3uUrl = 'nox_m3u_url';
  static const String keyEpgUrl = 'nox_epg_url';
  static const String keyRefreshInterval = 'nox_refresh_interval_minutes';

  /// LEGACY device-wide switch: re-fetch every enabled playlist on each
  /// launch. Now `PlaylistProfile.refreshAtStartup`, per playlist; this key is
  /// read once, by the migration that hands its value to the existing
  /// playlists, and by the phone pairing page of an older build.
  static const String keyUpdatePlaylistsAtStartup =
      'vesper_update_playlists_at_startup';

  /// Set once [keyUpdatePlaylistsAtStartup] has been handed to the playlists,
  /// so a playlist added afterwards keeps the per-playlist default instead of
  /// inheriting the old device-wide answer.
  static const String keyStartupRefreshMigrated =
      'nox_startup_refresh_per_playlist';

  /// Settings > Playback & preferences: buffering preset for the main player.
  /// Device-wide; 'auto' keeps the values this build is tuned with.
  static const String keyPlaybackBuffer = 'vesper_playback_buffer';

  /// Settings > Playback > Live buffer: live reserve in ms, -1 for Gradual.
  static const String keyLiveBufferMs = 'vesper_live_buffer_ms';

  /// Settings > Playback > Live TV pause & rewind: rolling live copy in minutes.
  static const String keyLiveRewindMinutes = 'vesper_live_rewind_min';

  /// Settings > Playback > Skip buttons: seconds per skip tap.
  static const String keySkipSeconds = 'vesper_skip_seconds';
  static const String keyTmdbApiKey = 'nox_tmdb_api_key';
  // Stremio-style subtitle add-ons (AddonService), JSON list.
  static const String keyAddons = 'vesper_addons';
  // Archive tab sources (Stremio-schema catalogs + streams), JSON list.
  static const String keyArchiveSources = 'vesper_archive_sources';

  /// Extras: titles played (newest first, JSON) and recent searches per
  /// category (JSON `{movie: [...], series: [...]}`). Sent with "Include
  /// Extras tab data" like the sources.
  static const String keyArchiveHistory = 'vesper_archive_history';
  static const String keyArchiveRecentSearches =
      'vesper_archive_recent_searches';
  // Online subtitle languages picked before, most recent first.
  static const String keyOnlineSubtitleLangs = 'vesper_online_sub_langs';
  // Subtitle choice per series (SubtitleTracks.rememberForSeries), JSON.
  static const String keySeriesSubtitles = 'vesper_series_subs';
  static const String keyWhatsNewTmdbLastRefreshed =
      'nox_whats_new_tmdb_last_refreshed';

  /// The curated "What's New" selection itself — see
  /// `PlaylistManager.refreshWhatsNewTmdbIfDue`'s doc comment for why
  /// this exists as a separately-persisted, ordered id list rather than
  /// just re-deriving "newest" from the provider catalog on every read:
  /// the actual selection now comes from matching TMDB's own trending/
  /// popular titles against the catalog, which is too expensive (a TMDB
  /// fetch plus a DB search per candidate) to redo on every carousel
  /// render. `Channel.id`s and `XtreamSeries.id`s respectively, in
  /// display order.
  static const String keyWhatsNewVodIds = 'nox_whats_new_vod_ids';
  static const String keyWhatsNewSeriesIds = 'nox_whats_new_series_ids';
  static const String keyFavorites = 'nox_favorites';
  static const String keyFavoriteSeries = 'nox_favorite_series';
  static const String keyHiddenGroups = 'nox_hidden_groups';

  /// A restricted ("kid") viewer's *shown*-groups allowlist — the inverse
  /// of [keyHiddenGroups]'s blocklist. See `ViewerProfile.isRestricted`'s
  /// doc comment for why a restricted viewer needs the opposite default
  /// (a newly-added category should start hidden for them, not visible).
  /// Namespaced per playlist exactly like [keyHiddenGroups].
  static const String keyShownGroups = 'nox_shown_groups';

  /// Per-channel hide, scoped to live TV only — for duplicate feeds a
  /// provider lists within an otherwise-wanted group (e.g. the same
  /// channel in both HD and HEVC), where hiding the whole group isn't
  /// an option. Namespaced per playlist exactly like [keyHiddenGroups].
  static const String keyHiddenChannels = 'nox_hidden_channels';

  /// Manual EPG channel-id assignment (see `Channel.epgIdOverride`) —
  /// `Channel.rawId` -> the EPG feed's own `<channel id>`, JSON-encoded
  /// since a `Map`, unlike the `Set`s above, needs more than
  /// `getStringList`/`setStringList`. Namespaced per playlist exactly
  /// like [keyHiddenChannels].
  static const String keyEpgIdOverrides = 'nox_epg_id_overrides';

  /// Manual cross-playlist "same real-world channel" link (see
  /// `PlaylistManager.channelLinkFor`) — lets a live channel on one
  /// playlist name its equivalent on another, for manual failover when
  /// this playlist's own server (and its own backup servers) are down.
  /// One-to-one only: a channel links to at most one other channel, not
  /// a chain across three+ playlists. `Channel.rawId` -> the target
  /// channel's own (playlistId, rawId) — JSON-encoded for the same reason
  /// as [keyEpgIdOverrides]. Namespaced per playlist like every other key
  /// here.
  static const String keyChannelLinks = 'nox_channel_links';

  /// Channel stations — groups of the same real-world channel across playlists
  /// (see `lib/models/station.dart`). One device-wide JSON blob rather than a
  /// per-playlist key, because a station spans playlists by definition, and not
  /// per-viewer either: it describes the catalogue, not a viewing profile.
  /// Coexists with [keyChannelLinks], which keeps naming a single manual
  /// failover target per channel.
  static const String keyStations = 'vesper_stations';

  /// Track automatic links and guide overrides separately per playlist. Manual changes remove
  /// the automatic marker so undoing auto-pairing cannot erase a manual choice.
  static const String keyAutoPairedChannelLinks = 'nox_auto_paired_links';
  static const String keyAutoPairedEpgOverrides = 'nox_auto_paired_epg';
  static const String keyFavoritedGroups = 'nox_favorited_groups';

  /// User-chosen group order (long-press a group → Move), per playlist and
  /// per viewer, one list per content type ('tv'/'vod'/'series'): the key
  /// gets a `_<type>` suffix before the usual playlist/viewer suffixes.
  static const String keyGroupOrder = 'nox_group_order';
  static const String keyRecentSearches = 'nox_recent_searches';

  /// The JSON-encoded `List<PlaylistProfile>` — the whole multi-playlist
  /// list lives in one SharedPreferences string, same "small scalar" shape
  /// as everything else in this section (unlike the EPG cache, which is
  /// genuinely large and lives in a disk cache file instead — see
  /// cacheFileEpgPrograms below). Deliberately NOT a cache file: this has
  /// to survive `StorageService.clearCache()`, which wipes the whole
  /// OS-reclaimable cache directory on purpose.
  static const String keyPlaylists = 'nox_playlists';

  /// One-time guard so `PlaylistManager._migrateLegacySinglePlaylist` only
  /// ever runs once per install, even across many future launches.
  static const String keyMigratedToMultiPlaylist =
      'nox_migrated_multi_playlist';
  static const String keyEpgCache = 'nox_epg_cache';
  static const String keyEpgLastUpdated = 'nox_epg_last_updated';
  static const String keyLastChannelId = 'nox_last_channel_id';
  static const String keyLastPositionPrefix = 'nox_last_position_';
  static const String keyLastDurationPrefix = 'nox_last_duration_';

  // --- Viewer profiles -----------------------------------------------------
  // See `ViewerProfile`'s doc comment for the feature this supports: several
  // viewers sharing one device/playlist set, each with their own favorites/
  // hidden-groups/watch-history. `mainViewerId`'s data lives under every
  // *existing* unsuffixed key above completely unchanged — an upgrading
  // install with no viewer profiles yet is simply "Main", reading exactly
  // what it already had, with no migration/data-movement step at all. Only
  // a second-or-later viewer's data gets the `__vp_<id>` suffix added by
  // `StorageService`'s viewer-scoping helpers.
  static const String mainViewerId = 'main';
  static const String keyViewerProfiles = 'nox_viewer_profiles';
  static const String keyActiveViewerId = 'nox_active_viewer';
  static const String keyParentalPin = 'nox_parental_pin';
  static const String keyPinFailCount = 'nox_pin_fail_count';
  static const String keyPinLockedUntil = 'nox_pin_locked_until';

  /// One-time guard — see `PlaylistManager`'s favorites-reconciliation step
  /// in its `init()`, which only ever needs to run once per install.
  static const String keyFavoritesDbReconciled = 'nox_fav_db_reconciled';

  /// Suffix appended to a per-viewer-scoped key for every viewer except
  /// [mainViewerId] — see `StorageService._vk`.
  static const String viewerKeySuffix = '__vp_';

  /// LEGACY global scalar — when the last full catalog sync completed.
  /// Per-playlist now (`'${keyLastFullSyncAt}_$playlistId'`, read/written
  /// via `StorageService.getLastFullSyncAt(playlistId)`/
  /// `setLastFullSyncAt`); this bare key is only read once, during
  /// migration. See PlaylistManager.needsFullSync/runFullCatalogSync.
  static const String keyLastFullSyncAt = 'nox_last_full_sync_at';

  /// How often a playlist may be *checked* for a provider-side change. The
  /// check costs one HEAD (M3U) or one category request (catalogue), not a
  /// download, so it can be far more frequent than "Update content every" —
  /// which is the point: a category the provider adds this evening shows up
  /// within a few minutes instead of after the whole interval.
  static const Duration playlistProbeInterval = Duration(minutes: 20);

  /// When the last change probe ran, per playlist (suffixed with its id), and
  /// the fingerprint the provider served at the last download.
  static const String keyLastContentCheck = 'nox_last_content_check';
  static const String keyContentSignature = 'nox_content_signature';

  /// When the mid-session tick last refreshed this playlist's channel list.
  /// Kept apart from the full-sync stamp on purpose: a channel refresh must
  /// not postpone the catalogue walk that the same interval schedules.
  static const String keyLastLiveRefresh = 'nox_last_live_refresh';

  /// How often a running app looks for a playlist whose channel list has come
  /// due. The look itself is a stored timestamp per playlist; only a due one
  /// downloads anything.
  static const Duration playlistRefreshTick = Duration(minutes: 30);

  /// LEGACY global scalar — "how often" for the above. Per-playlist now,
  /// as `PlaylistProfile.syncFrequencyHours`; this bare key is only read
  /// once, during migration. `defaultSyncFrequencyHours`/
  /// `syncFrequencyHoursOptions` below are still live — they're
  /// `PlaylistProfile.syncFrequencyHours`'s default value and the dropdown
  /// options in its detail-panel UI, not tied to this legacy key.
  static const String keySyncFrequencyDays = 'nox_sync_frequency_days';
  /// What a legacy single-playlist install fell back to, preserved for the
  /// one-time migration that reads [keySyncFrequencyDays].
  static const int legacyDefaultSyncFrequencyDays = 3;

  /// A fresh playlist's "Update content every". A day is too coarse for a
  /// provider that reshuffles categories more than once a day, and every
  /// launch is too often for one that doesn't, so the default sits between
  /// the two.
  static const int defaultSyncFrequencyHours = 12;

  /// The dropdown's [PlaylistProfile.syncFrequencyHours] choices. Hours below
  /// a day give the middle ground; whole days past it read as days.
  static const List<int> syncFrequencyHoursOptions = [
    6,
    12,
    24,
    72,
    168,
    240,
    336
  ];

  // LEGACY global scalars — one playlist's mode/login, superseded by
  // PlaylistProfile. Only read once, during migration.
  static const String keyPlaylistMode = 'nox_playlist_mode';
  static const String keyXtreamServer = 'nox_xtream_server';
  static const String keyXtreamUsername = 'nox_xtream_username';
  static const String keyXtreamPassword = 'nox_xtream_password';

  static const String keyShowClock = 'nox_show_clock';
  static const String keyMultiviewHideTips = 'vesper_multiview_hide_tips';
  static const String keyMultiviewQuad = 'vesper_multiview_quad';
  static const String keyResumeLastChannelAtStartup =
      'vesper_resume_last_channel_at_startup';

  /// Startup alternative to the full-screen resume above: the last channel
  /// plays in the guide's preview box. At most one of the two is on.
  static const String keyResumeLastChannelInGuide =
      'vesper_resume_last_channel_in_guide';
  static const String keyShowResumePill = 'vesper_show_resume_pill';

  /// Android: entering picture-in-picture when Home leaves the app while
  /// something plays. Off by default — PiP used to open on every Home press
  /// with no way to decline it.
  static const String keyPictureInPictureOnHome = 'vesper_pip_on_home';

  /// Hides the Movies and TV Shows tabs (and their search results) — for
  /// people who get movies/shows elsewhere (debrid etc.).
  static const String keyHideMoviesShows = 'vesper_hide_movies_shows';
  // Split from keyHideMoviesShows (which now only seeds these two).
  static const String keyHideMovies = 'vesper_hide_movies';
  static const String keyHideShows = 'vesper_hide_shows';
  static const String keyHideArchive = 'vesper_hide_archive';
  static const String keyHideMultiview = 'vesper_hide_multiview';

  /// Settings > Sports: hides the Sports entry in the TV rail and the phone
  /// tab bar. Hidden, not disabled — leagues, teams and channel picks stay.
  static const String keyHideSports = 'vesper_hide_sports';

  /// Fall over to a channel's linked backup after repeated buffering. Off by
  /// default — changing the stream under the viewer is only welcome if they
  /// asked for it.
  static const String keyAutoFailoverBuffering =
      'vesper_auto_failover_buffering';

  /// Settings > Playback: the master switch for the no-picture verdict
  /// itself. Off by default — the check names feeds the provider sells as
  /// working, and a viewer whose feed it reads wrongly must be able to stop
  /// it entirely rather than per channel.
  static const String keyDetectDeadFeeds = 'vesper_detect_dead_feeds';

  /// Settings > Playback: a music or radio channel is audio with nothing
  /// drawn, which the no-picture watchdog would otherwise call a dead feed.
  /// Off by default — a feed that never draws is still reported as down
  /// unless the viewer says these channels are working.
  static const String keyTreatMusicAsPlaying =
      'vesper_treat_music_as_playing';

  /// Sports tab, per viewer: leagues shown (ordered ids), spoiler mode, and
  /// the user's own game -> channel picks (JSON, see `SportsChannelPicks`).
  static const String keySportsLeagues = 'vesper_sports_leagues';
  static const String keySportsAddedLeagues = 'vesper_sports_added_leagues';
  static const String keySportsWithChannel = 'vesper_sports_with_channel';

  /// The Sports tab's "When" filter (`SportsTimeFilter.name`).
  static const String keySportsTimeFilter = 'vesper_sports_time_filter';
  static const String keySportsHideScores = 'vesper_sports_hide_scores';
  static const String keySportsHideMyTeamsScores =
      'vesper_sports_hide_my_teams_scores';
  static const String keySportsScoresScope = 'vesper_sports_scores_scope';

  /// Sports tab, per viewer: show the book's line on game cards.
  static const String keySportsShowOdds = 'vesper_sports_show_odds';

  /// Sports, per viewer: show the in-app kickoff banner before a followed
  /// team's game (on by default).
  static const String keySportsKickoffReminders =
      'vesper_sports_kickoff_reminders';
  static const String keySportsChannelPicks = 'vesper_sports_channel_picks';
  static const String keySportsBoardMap = 'vesper_sports_board_map';
  static const String keySportsFollowedTeams = 'vesper_sports_followed_teams';

  /// Sports tab, per viewer: how large each game card is drawn —
  /// 'small', 'standard' or 'large'.
  static const String keySportsCardSize = 'vesper_sports_card_size';

  /// Sports tab, per viewer: the playlist whose channels are matched
  /// first. Absent = whatever playlist is being browsed.
  static const String keySportsPreferredPlaylist =
      'vesper_sports_preferred_playlist';

  /// Per playlist: the viewer's display names for channels (`rawId` -> name),
  /// stamped on top of whatever the provider sends so a rename survives a
  /// refresh. See `ChannelRenames`.
  static const String keyChannelNames = 'vesper_channel_names';

  /// Words the viewer asked the clean-up rules to strip from channel names
  /// wherever they appear. Empty until they add one.
  static const String keyChannelCleanupWords = 'vesper_channel_cleanup_words';

  /// Per viewer: the optional opening league, stored under its legacy key.
  static const String keySportsFavoriteLeague = 'vesper_sports_favorite_league';

  static const String keyPaletteId = 'nox_palette_id';

  /// Surface style for the whole device: 'classic' keeps the existing
  /// geometry, 'modern' rounds surfaces up and softens focus. Independent
  /// of the colour palette above.
  static const String keySurfaceStyle = 'nox_surface_style';

  /// UI layout: 'auto' picks phone vs TV by screen size, 'phone'/'tv' force
  /// one regardless — needed because plenty of real Android boxes (this
  /// one included) aren't officially certified Android TV devices, so
  /// there's no fully reliable automatic signal for "this is a TV".
  static const String keyLayoutMode = 'nox_layout_mode';

  /// This device's pending internet transfer (`cloud_transfer.dart`), JSON
  /// `{"code": "...", "expires": <ms>}` — so Send can show it again and
  /// delete it. Device-only: never part of a transfer.
  static const String keyCloudTransfer = 'vesper_cloud_transfer';

  /// Cloud sync between this household's TVs (no account): the 16-byte sync
  /// secret as base64, this TV's random device id, and the last agreed snapshot
  /// plus what the preferences held then (`{"version":…, "values":…,
  /// "stamps":…, "applied":…}`). The secret, the device and the cursor never
  /// leave this TV — not in a transfer, not in a sync payload.
  static const String keySyncSecret = 'vesper_sync_secret';
  static const String keySyncDevice = 'vesper_sync_device';

  /// This device's own name, kept so a rejoin can publish it again. Local only:
  /// other devices read the copy in the store.
  static const String keySyncDeviceName = 'vesper_sync_device_name';
  static const String keySyncCursor = 'vesper_sync_cursor';

  /// One in-flight configuration replacement (backup restore or device
  /// transfer), staged before any key is touched so a killed process can
  /// finish the replacement on the next launch instead of leaving a mix of
  /// old and new settings. Device-only: never travels in a transfer or sync.
  static const String keyPendingReplace = 'vesper_pending_replace_v1';

  /// Where the sync store lives. Defaults to the hosted relay so a TV just
  /// works — the Sync screen's address field stays as an override for a
  /// self-hosted Worker or a Pi on the LAN. Override the default at build
  /// time with `--dart-define=SYNC_SERVER=https://...` for a different fork.
  static const String keySyncServer = 'vesper_sync_server';
  static const String defaultSyncServer = String.fromEnvironment(
    'SYNC_SERVER',
    defaultValue: 'https://streamsports-sync.streamsports.workers.dev',
  );

  /// Hosts this app used to ship as the default. A TV that pressed Save while
  /// one of these was the default stored it verbatim, and the host no longer
  /// answers, so [StorageService.getSyncServer] reads it as unset instead of
  /// leaving that TV permanently pointed at a dead address.
  static const List<String> retiredSyncServers = <String>[
    'https://streamsports-sync.mattmasters.workers.dev',
  ];

  /// UI language for the whole device (not per viewer): 'auto' follows the
  /// system language, or a language code ('en', 'fr', 'es', 'it'). See lib/l10n/l10n.dart.
  static const String keyLanguage = 'vesper_language';

  /// Windows: windowed instead of full screen, and the window's last
  /// bounds ("x,y,w,h") — see DesktopWindow. This PC only.
  static const String keyWindowsWindowed = 'vesper_windows_windowed';
  static const String keyWindowsBounds = 'vesper_windows_bounds';

  /// Fullscreen player: zoom the picture to fill the screen (crops the
  /// edges) instead of fitting it with black bars — the player's ⛶ button.
  /// This device only (a phone and a TV want different things).
  static const String keyVideoFill = 'vesper_video_fill';

  /// 24-hour (default) vs 12-hour times everywhere — `utils/time_format.dart`.
  static const String keyTime24h = 'vesper_time_24h';

  /// Release tag the launch update popup was told to skip
  /// (`widgets/update_prompt.dart`); a newer tag is offered again.
  static const String keySkippedUpdateVersion = 'vesper_skipped_update';

  /// When the in-app updater last asked GitHub for a newer build.
  static const String keyLastUpdateCheck = 'vesper_last_update_check';

  /// Update channel the in-app updater follows: 'stable' (default, only
  /// promoted builds from `stable-latest`) or 'early' (newest beta from
  /// `beta-latest`). One app id, one versionCode stream; this only chooses
  /// which rolling release is checked.
  static const String keyUpdateChannel = 'vesper_update_channel';
  static const String updateChannelStable = 'stable';
  static const String updateChannelEarly = 'early';

  /// Next splash greeting to show (index into SplashGreeting.bank).
  static const String keySplashGreeting = 'vesper_splash_greeting';

  /// Live TV presentation: 'live' (single-channel now/next) or 'timeline'
  /// (cable-guide grid, all visible channels at once).
  static const String keyGuideViewMode = 'nox_guide_view_mode';

  /// Timeline guide only: the live video fills the whole screen behind a
  /// translucent guide (and a 3-row grid) instead of the small corner box.
  static const String keyGuideFullVideo = 'vesper_guide_full_video';

  /// LEGACY global scalar — "enable/disable playlist" (freeing a
  /// provider's connection slot for another device without touching
  /// cached catalog/credentials). Per-playlist now, as
  /// `PlaylistProfile.enabled`; this bare key is only read once, during
  /// migration.
  static const String keyPlaylistEnabled = 'nox_playlist_enabled';

  /// Duo-tone accent palettes offered in Settings > Theme — replaced the
  /// old flat single-color presets, which couldn't represent a deliberate
  /// two-hue "cyberpunk" accent (Material's `ColorScheme.fromSeed` only
  /// derives one hue's tonal ramp). "Dark/Gold" is deliberately the most
  /// restrained of the set — muted rather than neon — so there's a safe
  /// option for a shared device an older user might also use.
  static const List<CyberpunkPalette> cyberpunkPalettes = [
    CyberpunkPalette(
      id: 'classic_tv',
      label: 'Dark grey',
      primary: Color(0xFF90CAF9),
      secondary: Color(0xFF90CAF9),
      description: 'Our original look · slate surfaces, cool blue accents',
    ),
    CyberpunkPalette(
      id: 'oled',
      label: 'OLED black',
      primary: Color(0xFF90CAF9),
      secondary: Color(0xFF90CAF9),
      description: 'True black surfaces · soft blue accents',
    ),
    CyberpunkPalette(
      id: 'light',
      label: 'Light',
      primary: Color(0xFF17649B),
      secondary: Color(0xFF17649B),
      description: 'Soft white surfaces · deep blue accents',
    ),
    CyberpunkPalette(
      id: 'midnight',
      label: 'Midnight',
      primary: Color(0xFF64C7FF),
      secondary: Color(0xFF8B7CFF),
      description: 'Deep navy surfaces · cyan and indigo accents',
    ),
    CyberpunkPalette(
      id: 'ember',
      label: 'Ember',
      primary: Color(0xFFFFB459),
      secondary: Color(0xFFFF7A59),
      description: 'Warm charcoal surfaces · amber and coral accents',
    ),
    CyberpunkPalette(
      id: 'forest',
      label: 'Forest',
      primary: Color(0xFF6FE3A8),
      secondary: Color(0xFF7FD7FF),
      description: 'Muted green surfaces · mint and ice accents',
    ),
    CyberpunkPalette(
      id: 'stadium_night',
      label: 'Lime black',
      primary: Color(0xFFC8F04A),
      secondary: Color(0xFF7FD7FF),
      description: 'True black surfaces · electric lime LIVE and focus',
      trueBlack: true,
    ),
    // The 49ers look: black first, then gold and scarlet. Gold is the focus
    // accent rather than the red on purpose — the team's #AA0000 sits too
    // close to pure black to carry a focus border or a text label at ten
    // feet, so the scarlet is lifted just far enough to stay legible (4.8:1)
    // and kept to badges, swatches and the second gradient stop.
    CyberpunkPalette(
      id: 'gold_rush',
      label: 'Gold Rush',
      primary: Color(0xFFE3B448),
      secondary: Color(0xFFE03A45),
      description: 'True black surfaces · 49ers gold focus and scarlet accents',
      trueBlack: true,
    ),
    // Five team palettes on the same true-black surface as Lime black and
    // Gold Rush. The accent carries the focus ring, the focused label and the
    // selection, so each team's own colour was measured against black and
    // lifted only as far as a 1.5px border and ten-foot text need: Phillies
    // #E81828 is 4.57:1 (no headroom, lifted to #EE2E3C at 5.1:1), Eagles
    // Kelly green #00843D is 4.36:1 and fails (lifted to #009A44 at 5.7:1),
    // Giants orange #FD5A1E already reads (6.7:1) and is untouched, Clemson's
    // purple #522D80 is 2.05:1 (lifted to #9A67D8 at 5.3:1), and Penn State's
    // navy #041E42 is 1.3:1 (lifted to #4489D6 at 5.8:1). White is the
    // Philadelphia pair's second accent because it is the teams' actual
    // second colour, not a stand-in for a missing hue.
    CyberpunkPalette(
      id: 'red_october',
      label: 'Red October',
      primary: Color(0xFFEE2E3C),
      secondary: Color(0xFFF4F6F8),
      description: 'True black surfaces · Phillies red focus, white accents',
      trueBlack: true,
    ),
    CyberpunkPalette(
      id: 'orange_friday',
      label: 'Orange Friday',
      primary: Color(0xFFFD5A1E),
      // The Giants' own cream, not a second orange.
      secondary: Color(0xFFF4E8DE),
      description: 'True black surfaces · Giants orange focus, cream accents',
      trueBlack: true,
    ),
    CyberpunkPalette(
      id: 'philly_special',
      label: 'Philly Special',
      primary: Color(0xFF009A44),
      secondary: Color(0xFFF1F5F2),
      description: 'True black surfaces · Kelly green focus, white accents',
      trueBlack: true,
    ),
    CyberpunkPalette(
      id: 'death_valley',
      label: 'Death Valley',
      // Purple carries focus, not the orange: it is the half of Clemson's
      // pairing no other palette owns, and a second orange focus ring would
      // have read as Orange Friday. #522D80 lifts to 5.3:1 for the ring.
      primary: Color(0xFF9A67D8),
      secondary: Color(0xFFF56600),
      description: 'True black surfaces · Clemson purple and orange accents',
      trueBlack: true,
    ),
    CyberpunkPalette(
      id: 'happy_valley',
      label: 'Happy Valley',
      primary: Color(0xFF4489D6),
      secondary: Color(0xFFF2F7FF),
      description: 'True black surfaces · Penn State blue focus, white accents',
      trueBlack: true,
    ),
  ];

  // On-disk cache file names (under the OS temp/cache directory — safe to
  // lose; the app just re-fetches from the network if they're missing).
  static const String cacheFileM3uChannels = 'm3u_channels';
  static const String cacheFileLiveChannels = 'xtream_live_channels';
  static const String cacheFileLiveCategories = 'xtream_live_categories';
  /// The scoped Xtream probe's own state: which live category to ask
  /// next, and the last signature and display name of each category it
  /// has seen. One short line per category, per playlist.
  static const String cacheFileLiveProbeIndex = 'xtream_live_probe';
  static const String cacheFileVodCategories = 'xtream_vod_categories';
  static const String cacheFileSeriesCategories = 'xtream_series_categories';
  // Per-category VOD/series *items* (not just the category list above) live
  // in CatalogDatabase (a real local database) now, not a JSON file per
  // category — see that class's doc comment for why.

  /// EPG programme cache. Was a SharedPreferences string (`keyEpgCache`,
  /// kept below only so `clearCache` can sweep away any leftover value
  /// from before this changed) — SharedPreferences backs onto a single XML
  /// file the OS loads whole, which is a bad fit for a full-catalog EPG
  /// blob that can be many MB; moved to the same disk-file cache the
  /// playlist/catalog data already uses.
  /// Superseded by `EpgDatabase` — kept only so `EpgService.init` can
  /// delete the leftover file on upgrading installs.
  static const String cacheFileEpgPrograms = 'epg_programs';

  /// Rolling window `EpgDatabase` keeps. Past: the Timeline guide shows 1 h
  /// back, so 2 h covers it; a future catch-up feature widens just this
  /// (no schema change). Future: anything *starting* within 36 h — with the
  /// 12 h default refresh that leaves ~24 h of guide if refreshes fail or
  /// the box stays off.
  static const Duration epgPastRetention = Duration(hours: 2);
  static const Duration epgFutureWindow = Duration(hours: 36);

  /// EPG auto-refresh. Was 15-120 min — each refresh is ~45 s of heavy
  /// work on a Formuler (measured). Faster windows are opt-in again, but a
  /// refresh now only runs once the stored guide is actually older than the
  /// interval, so a 30-minute choice on a box that is off most of the day
  /// costs one refresh at launch rather than a refresh every half hour.
  /// A stored legacy value falls back to the default (see
  /// `StorageService.getRefreshInterval`).
  static const int defaultRefreshIntervalMinutes = 720;
  static const List<int> refreshIntervalOptions = [
    30,
    60,
    120,
    180,
    360,
    720,
    1440
  ];
}
