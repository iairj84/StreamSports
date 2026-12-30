import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/channel.dart';
import 'screens/multiview_screen.dart';
import 'screens/player_screen.dart';
import 'screens/setup_from_phone_screen.dart';
import 'screens/settings/add_playlist_screen.dart';
import 'screens/tv_home_screen.dart';
import 'screens/welcome_add_playlist_screen.dart';
import 'services/app_preferences.dart';
import 'services/catalog_database.dart';
import 'services/cloud_sync_service.dart';
import 'services/database_runtime.dart';
import 'services/device_memory_service.dart';
import 'services/epg_service.dart';
import 'services/kickoff_reminders.dart';

import 'services/live_sports_channels.dart';
import 'services/persistent_image_cache.dart';
import 'services/playback_service.dart';
import 'services/playlist_manager.dart';
import 'services/sports_browse_cache.dart';
import 'services/sports_channel_matcher.dart';
import 'services/sports_service.dart';
import 'services/storage_service.dart';
import 'utils/playback_buffer.dart';

import 'utils/constants.dart';
import 'utils/fetch_error_text.dart';
import 'utils/route_observer.dart';
import 'utils/splash_greeting.dart';
import 'utils/tv_theme.dart';

import 'screens/settings/app_update_screen.dart';
import 'services/app_update_service.dart';
import 'widgets/update_prompt.dart';
import 'widgets/kickoff_banner.dart';
import 'widgets/live_resume_hint.dart';
import 'widgets/native_tile_hole.dart';
import 'widgets/preview_pip_launcher.dart';
import 'l10n/l10n.dart';
import 'services/channel_names.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) await configureAndroidDatabaseWorkers();

  // Before runApp so the splash text is already in the right language.
  // Read straight from SharedPreferences: StorageService isn't up yet.
  try {
    final prefs = await SharedPreferences.getInstance();
    await L10n.apply(prefs.getString(AppConstants.keyLanguage) ?? 'auto');
    await SplashGreeting.pickNext(prefs);
  } catch (_) {
    await L10n.apply('auto');
  }
  await _configureImageCache();
  // Keep image files and their cache index in persistent storage so OS cleanup cannot leave
  // valid index entries pointing to missing posters.
  CachedNetworkImageProvider.defaultCacheManager = persistentImageCacheManager;
  // Let a cold Sports Hub open show the last completed board while it rechecks.
  SportsBrowseCache.shared.enableDisk();
  runApp(const NoxIptvApp());
}

/// Bound decoded artwork independently of the catalogue size. The player,
/// guide database and OS need headroom while the TV is decoding video.
Future<void> _configureImageCache() async {
  final info = await DeviceMemoryService.getMemoryInfo();
  PaintingBinding.instance.imageCache.maximumSize = 512;
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      imageCacheBudgetBytes(info);
  // Memory-constrained devices skip the second sports discovery isolate,
  // whose duplicate index risks a memory-pressure kill (and a full
  // restart) of the first-open match. The line sits well below Multiview's
  // 3GB tile budget: a 3GB-class TV box handles the sports peak, it just
  // must not serialize discovery for no reason.
  SportsChannelMatcher.lowMemoryDevice =
      info == null || info.totalMemGB < 2;
}

/// Restores settings before opening the app. Playlist caches and the guide
/// continue loading in the background so startup does not wait on the network.
class NoxIptvApp extends StatefulWidget {
  const NoxIptvApp({super.key});

  @override
  State<NoxIptvApp> createState() => _NoxIptvAppState();
}

class _NoxIptvAppState extends State<NoxIptvApp>
    with WidgetsBindingObserver {
  // Nullable rather than `late final`: the startup error screen's Retry has to
  // run bootstrap a second time, and a late final can only be assigned once
  // (a retry used to fail with LateInitializationError instead of recovering).
  StorageService? _storageInstance;
  CatalogDatabase? _catalogDbInstance;
  AppPreferences? _preferencesInstance;
  PlaylistManager? _playlistManagerInstance;
  EpgService? _epgServiceInstance;
  PlaybackService? _playbackServiceInstance;
  AppUpdateService? _appUpdateServiceInstance;
  CloudSyncService? _cloudSyncInstance;

  StorageService get _storage => _storageInstance!;
  CatalogDatabase get _catalogDb => _catalogDbInstance!;
  AppPreferences get _preferences => _preferencesInstance!;
  PlaylistManager get _playlistManager => _playlistManagerInstance!;
  EpgService get _epgService => _epgServiceInstance!;
  PlaybackService get _playbackService => _playbackServiceInstance!;
  AppUpdateService get _appUpdateService => _appUpdateServiceInstance!;
  CloudSyncService get _cloudSync => _cloudSyncInstance!;

  bool _bootstrapping = false;
  bool _ready = false;

  /// True while waiting on [WelcomeAddPlaylistScreen]'s answer — shown once,
  /// right after [PlaylistManager.init] confirms a brand-new install has
  /// zero playlists configured, since nothing else in the app hints that
  /// content lives behind Settings > Playlist Manager rather than just
  /// showing up on its own.
  bool _newUserPromptPending = false;
  Completer<WelcomeChoice>? _newUserPromptCompleter;

  /// Set from [WelcomeAddPlaylistScreen]'s answer, consumed once `_ready`
  /// flips true (see `_buildReadyContent`'s `build` doc comment below) —
  /// can't just push [AddPlaylistScreen] or [SetupFromPhoneScreen] directly
  /// from the prompt itself, since the real `MaterialApp`/`Navigator` this
  /// screen's bootstrap gate runs ahead of doesn't exist yet at that point.
  WelcomeChoice? _pendingWelcomeChoice;

  Future<WelcomeChoice> _confirmNewUserWantsPlaylist() {
    final completer = Completer<WelcomeChoice>();
    _newUserPromptCompleter = completer;
    if (mounted) setState(() => _newUserPromptPending = true);
    return completer.future;
  }

  void _respondToNewUserPrompt(WelcomeChoice choice) {
    if (mounted) setState(() => _newUserPromptPending = false);
    _newUserPromptCompleter?.complete(choice);
    _newUserPromptCompleter = null;
  }

  /// Lets background work (the initial playlist load finishing, "Update
  /// content" finishing) show a brief toast without needing a BuildContext
  /// tied to whatever screen happens to be on top — same trick other IPTV
  /// players use for their "refresh complete" notification.
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();

  /// Lets [LiveResumeHint] push the fullscreen player back on top from
  /// its own position in the tree — it sits as a *sibling* of the
  /// Navigator (see `builder` below), deliberately, so its hold-Right
  /// gesture and reminder text work from any screen; `Navigator.of
  /// (context)` from there would find nothing, since siblings aren't
  /// ancestors.
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  String _splashStatus = tr('Starting...');
  String? _bootstrapError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A session ends with the store up to date instead of waiting on a timer
    // that will never fire again.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_cloudSyncInstance?.flush());
    } else if (state == AppLifecycleState.resumed) {
      // Coming back after the app sat in the background is the cheapest moment
      // to notice a provider added a channel while it was away.
      _probePlaylistChanges();
      // A phone unlocked after hours is the other case the launch schedule
      // cannot cover: its interval may have passed while the app was open.
      _refreshDuePlaylists();
      // A TV that sat in the background catches up on the household now
      // instead of waiting for the next tick.
      unawaited(_cloudSyncInstance?.onResume());
      // Kickoff reminders are in-app only: catch up at once on return instead
      // of waiting for the next 30-second poll.
      KickoffReminders.instance.refreshNow();
    }
  }

  Timer? _playlistProbeTimer;

  /// Asks each playlist whether the provider changed anything, every
  /// [AppConstants.playlistProbeInterval] while the app is up.
  ///
  /// "Update content every" answers "how often is a download worth it"; a
  /// provider that adds its game-day channels at 09:00 leaves a playlist synced
  /// at 06:00 without them until the afternoon. The probe is the cheap question
  /// that fills that gap — a HEAD for an M3U file, which is why it can run far
  /// more often than the download it may trigger. Silent, like the schedule.
  ///
  /// The first probe is not fired here: the caller chains it after the launch
  /// schedule, since asking mid-download would compare against the fingerprint
  /// of the content being replaced and fetch the same playlist twice.
  void _startPlaylistProbe() {
    _playlistProbeTimer?.cancel();
    _playlistProbeTimer = Timer.periodic(
        AppConstants.playlistProbeInterval, (_) => _probePlaylistChanges());
  }

  void _probePlaylistChanges() {
    if (_playlistManagerInstance == null) return;
    // A backgrounded app would only wake the radio to learn nothing changed.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    unawaited(_playlistManager.probeForContentChanges());
  }

  Timer? _playlistRefreshTimer;

  /// Gives the interval schedule a way to run while the app stays open.
  ///
  /// "Update content every" was only read during `_bootstrap`, so a phone left
  /// running for days never re-synced — the setting quietly meant "next time
  /// you restart". The tick only compares a stored timestamp per playlist and
  /// fetches the ones that are due, so a tick with nothing due costs nothing.
  void _startPlaylistRefreshTick() {
    _playlistRefreshTimer?.cancel();
    _playlistRefreshTimer = Timer.periodic(
        AppConstants.playlistRefreshTick, (_) => _refreshDuePlaylists());
  }

  void _refreshDuePlaylists() {
    final manager = _playlistManagerInstance;
    if (manager == null) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    // A download shares the account's connection allowance with the stream on
    // screen, and a channel list is not worth dropping a picture for.
    if (_playbackService.isPlayingSomething) return;
    unawaited(manager.refreshLiveChannelsIfDue());
  }

  Future<void> _bootstrap() async {
    if (_bootstrapping) return;
    _bootstrapping = true;
    _disposeServices();
    if (mounted) {
      setState(() {
        _bootstrapError = null;
        _ready = false;
        _newUserPromptPending = false;
        _pendingWelcomeChoice = null;
        _splashStatus = tr('Starting...');
      });
    }
    try {
      _storageInstance = StorageService();
      await _storage.init();
      // Applied before the first player exists; Settings re-applies it.
      applyPlaybackBufferPreset(_storage.getPlaybackBuffer());
      _cloudSyncInstance = CloudSyncService(_storage);
      // One pull before anything reads the preferences: a change made on
      // another TV is already here when the services load. Capped, and local
      // data wins every failure, so a slow store never blocks the splash.
      if (mounted) setState(() => _splashStatus = tr('Syncing TVs...'));
      await _cloudSync.syncBeforeLoad();
      ChannelRenames.bind(_storage);
      if (mounted) setState(() => _splashStatus = tr('Loading settings...'));
      LiveResumeHint.pillEnabled.value = _storage.getShowResumePill();

      _preferencesInstance = AppPreferences(_storage);
      await _preferences.init();
      // Asked once per launch, before anything decides a layout — see
      // DeviceTypeService for why screen width couldn't answer this.
      _preferences.isTelevision = await DeviceTypeService.isTelevision();
      // TV starts with a transparent Flutter window (MainActivity.getBackgroundMode);
      // Multiview then draws each tile into its own SurfaceView behind Flutter.
      NativeMultiviewTiles.enabled =
          Platform.isAndroid && _preferences.isTelevision;

      _catalogDbInstance = CatalogDatabase();

      _playlistManagerInstance = PlaylistManager(_storage, _catalogDb);
      _epgServiceInstance = EpgService(_storage);
      // The guide row a station shows depends on which member the guide has
      // data for; binding the answer here keeps the manager off the EPG and the
      // check a set lookup instead of a query per row.
      _playlistManager.bindStationCoverage(
        hasPrograms: _epgService.hasPrograms,
        revision: () => _epgService.changeRevision,
      );
      _epgService.portalSources = _playlistManager.portalGuideSources;
      _epgService.supplementarySources =
          () => _playlistManager.supplementaryGuideSources(_epgService);
      _epgService.onSupplementaryGuidesUpdated =
          () => _playlistManager.finishSupplementaryGuides(_epgService);
      // Extra guides are only useful once their listings reach a channel. Many
      // publish different channel ids than the playlist's own tvg-ids, so a
      // completed refresh pairs channels that still have no listings with an
      // unambiguous name match instead of leaving those feeds unseen.
      _epgService.onGuidesRefreshed = () async {
        await _playlistManager.ensureLiveChannelsLoaded();
        return (await _playlistManager.autoPairEpgIds(_epgService)).length;
      };
      // Started during the splash, not after it: it only opens the EPG
      // database and preloads now/next for every channel (a few thousand
      // rows, SQLite on its own thread), so it doesn't compete with the
      // catalog for the CPU the way the old full JSON decode would have.
      // Not awaited — the splash never waits on it; the post-splash chain
      // below awaits the same future.
      unawaited(_epgService.init());
      _playbackServiceInstance = PlaybackService(_storage, _playlistManager);
      _appUpdateServiceInstance = AppUpdateService(_storage);

      // Restore local settings first. The Live TV/Sports layout remains usable
      // while a missing cache is recovered; it never needs the movie/series
      // catalogue to finish before opening.
      if (mounted) setState(() => _splashStatus = tr('Loading playlists...'));
      // Keep startup independent of movie/series library size. Libraries fetch
      // category names and the selected category only when opened.
      await _playlistManager.init(restoreInBackground: true);
      if (_playlistManager.profiles.isEmpty) {
        _pendingWelcomeChoice = await _confirmNewUserWantsPlaylist();
      }
      if (mounted) setState(() => _ready = true);
      // In-app kickoff banner for followed teams. Its first check is silent
      // and never blocks the UI.
      KickoffReminders.instance.start(
          storage: _storage,
          playlist: _playlistManager,
          epg: _epgService);
      // Live keys now apply the moment they arrive; the fingerprint tick
      // sends this TV's own changes. Both need the services above.
      _cloudSync
        ..attachLive(
            playlistManager: _playlistManager,
            preferences: _preferences,
            canApplyIdle: () =>
                !(_playbackServiceInstance?.isPlayingSomething ?? false) &&
                !(_playlistManagerInstance?.isLoading ?? false),
            reloadPlaylists: () => _playlistManager.reloadFromStorage(),
            reloadSettings: () => _preferences.reloadAfterReplace(),
            reloadSports: () async => SportsService.notifyPreferencesChanged())
        ..start();
      // The dictionary's first build scans the whole programme table in one
      // transaction on the guide's only connection, so it waits for the
      // first painted frame instead of joining the matcher warm-up below.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _epgService.warmSportsSearchSoon(delay: Duration.zero);
      });
      final welcomeChoice = _pendingWelcomeChoice;
      _pendingWelcomeChoice = null;
      if (welcomeChoice != null && welcomeChoice != WelcomeChoice.skip) {
        // Same reasoning as the toast above — the real Navigator this
        // pushes onto doesn't exist until this build lands.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _navigatorKey.currentState?.push(MaterialPageRoute(
              builder: (_) => welcomeChoice == WelcomeChoice.phoneSetup
                  ? const SetupFromPhoneScreen()
                  : const AddPlaylistScreen()));
        });
      }
      // `_epgService.init()` was started during the splash (see above);
      // awaiting it here only makes sure startAutoRefresh sees whether the
      // database has data — which decides if a refresh is due right away.
      unawaited(() async {
        await _playbackService.init();
        // The guide preload can take about a minute on a 12,000-channel
        // playlist, and everything the Sports hub needs used to wait behind
        // it — or, for its event feeds, for the viewer to open the hub. The
        // channel index reads the live catalogue and the event feeds read the
        // score services; neither needs the guide store, so both start here
        // and only the guide pass waits for the preload.
        final guideReady = _epgService.init();
        final restored = _playlistManager.whenRestored;
        final sportsWarm = _warmSportsMatcher(guideReady);
        unawaited(sportsWarm);
        unawaited(_warmSportsEvents());
        // Live TV's pinned Live Sports category is the one guide entry that has
        // to run the matcher before it can draw a row. It waits in line behind
        // the warm-ups it depends on instead of behind the viewer's Select.
        unawaited(sportsWarm.then((_) => _warmLiveSports()));
        await Future.wait([
          restored.then((_) => _autoResumeLastChannel()),
          guideReady,
        ]);
        _epgService.startAutoRefresh(
            _storage.getRefreshInterval(), _epgSources);
        // Settings > General: an opt-in launch refresh of every playlist. The
        // guide keeps its own schedule (startAutoRefresh above) instead of
        // following this download; a slow provider never holds up the app.
        // Each playlist's own "Update at startup" switch, plus its own "Update
        // content every" interval, run in the background so a slow or large
        // playlist never holds up the launch.
        final scheduled = _playlistManager.refreshStalePlaylists();
        // New channels that appear between scheduled downloads — see
        // _startPlaylistProbe.
        _startPlaylistProbe();
        // And the interval itself, for an app that never restarts.
        _startPlaylistRefreshTick();
        unawaited(scheduled.whenComplete(_probePlaylistChanges));
        // Library metadata is fetched only when a title is opened.
      }());
      // Never blocks the splash: a slow or offline check just means no prompt.
      unawaited(_offerUpdateIfAvailable());
    } catch (e) {
      // Surfaces any unexpected startup failure as a retryable screen
      // instead of leaving the app stuck on the splash spinner forever.
      // Scrubbed like any other provider failure: a startup error can quote a
      // playlist address, and this text is shown (and screenshotted).
      if (mounted) setState(() => _bootstrapError = safeFetchError(e));
    } finally {
      _bootstrapping = false;
    }
  }

  /// Drops the previous service graph before a retry, so a failed attempt's
  /// timers, database work and decoder do not survive into the next one.
  /// Everything is best-effort: a teardown failure must never block Retry.
  void _disposeServices() {
    KickoffReminders.instance.stop();
    _playlistProbeTimer?.cancel();
    _playlistProbeTimer = null;
    _playlistRefreshTimer?.cancel();
    _playlistRefreshTimer = null;
    final epg = _epgServiceInstance;
    final playback = _playbackServiceInstance;
    final manager = _playlistManagerInstance;
    final preferences = _preferencesInstance;
    final cloudSync = _cloudSyncInstance;
    _epgServiceInstance = null;
    _playbackServiceInstance = null;
    _playlistManagerInstance = null;
    _preferencesInstance = null;
    _cloudSyncInstance = null;
    _storageInstance = null;
    _catalogDbInstance = null;
    _appUpdateServiceInstance = null;
    try {
      playback?.dispose();
    } catch (_) {}
    try {
      epg?.dispose();
    } catch (_) {}
    try {
      manager?.dispose();
    } catch (_) {}
    try {
      preferences?.dispose();
    } catch (_) {}
    try {
      cloudSync?.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposeServices();
    super.dispose();
  }

  /// Offers a newer published build at launch — at most once per
  /// [AppUpdateService.checkInterval], and never for a build the viewer
  /// already skipped. Waits for the Navigator so the prompt has a route.
  Future<void> _offerUpdateIfAvailable() async {
    if (!AppConstants.updatesEnabled) return;
    final release = await _appUpdateService.checkIfDue();
    if (release == null || !mounted) return;
    BuildContext? host;
    for (var attempt = 0; attempt < 20 && host == null; attempt++) {
      host = _navigatorKey.currentContext;
      if (host != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted) return;
    }
    if (host == null || !host.mounted) return;
    final choice =
        await showUpdatePrompt(host, release, _appUpdateService.currentLabel);
    if (!mounted) return;
    switch (choice) {
      case UpdatePromptChoice.update:
        _navigatorKey.currentState?.push(
            MaterialPageRoute(builder: (_) => const AppUpdateScreen()));
      case UpdatePromptChoice.skip:
        await _appUpdateService.skipCurrent();
      case UpdatePromptChoice.later:
      case null:
        break;
    }
  }

  /// Resume the last live channel according to startup preferences: fullscreen, guide preview
  /// or a pending-resume hint. Resolve the stored channel only after the live catalogue is
  /// available.
  Future<void> _autoResumeLastChannel() async {
    if (const bool.fromEnvironment('IPTV_DISABLE_AUTOPLAY')) return;
    if (_playbackService.isPlayingSomething) return;
    final lastId = _storage.getLastChannelId();
    if (lastId == null) return;
    await _playlistManager.ensureLiveChannelsLoaded();
    // Settings > General > Startup (both platforms): full screen (default),
    // or playing in the guide's preview box, or neither.
    final fullscreen = _storage.getResumeLastChannelAtStartup();
    final inGuide = !fullscreen && _storage.getResumeLastChannelInGuide();
    // visibleChannels, not the raw `channels` getter — a restricted
    // viewer's last-played channel may have had its group hidden since
    // they last watched (by whoever set up their profile), and silently
    // offering it to resume into would bypass that the same way an
    // unfiltered search result would.
    Channel? resume;
    for (final channel in _playlistManager.visibleChannels(category: 'tv')) {
      if (channel.id == lastId) {
        resume = channel;
        break;
      }
    }
    // A station row stands for several feeds: the member that was playing may
    // no longer be the row, and the guide must still resume onto its station.
    resume ??= _playlistManager.stationRowForChannelId(lastId);
    final channel = resume;
    if (channel == null) return;
    if (inGuide) {
      if (_playbackService.isPlayingSomething) return;
      await _playbackService.play(channel);
    } else if (fullscreen) {
      if (_playbackService.isPlayingSomething) return;
      final navigator = _navigatorKey.currentState;
      if (navigator != null) PlayerScreen.open(navigator, channel);
    } else {
      _playbackService.setPendingResumeChannel(channel);
    }
  }

  /// Sources for the normal programme-guide refresh.
  List<EpgSource> _epgSources() => _playlistManager.epgSources();

  /// Background sports index warmup: same channel order the Sports hub
  /// itself would pass (preferred playlist first), so its preparation is
  /// reused instead of rebuilt. Never blocks startup; failures just leave
  /// the hub to index on first open as before.
  Future<void> _warmSportsMatcher(Future<void> guideReady) async {
    try {
      await _playlistManager.ensureLiveChannelsLoaded();
      final channels = SportsChannelMatcher.matchChannels(
        _playlistManager,
        preferredId: _storage.getSportsPreferredPlaylistId(),
      );
      if (channels.isEmpty) return;
      final matcher = SportsChannelMatcher.shared(_epgService);
      // Index first, without discovery: discovery reads the store, which the
      // preload is still using, and the index needs neither.
      await matcher.prepare(channels);
      // The guide reads share the store's single connection with the preload,
      // so they wait for the last of it rather than queueing a minute of
      // now/next reads behind their own query. The second prepare is free for
      // the index (same signature) and asks for discovery explicitly, which is
      // what the hub would otherwise only begin once it was opened. It is
      // cached on the matcher, and the hub's first pass reuses it.
      await guideReady;
      await matcher.prepare(channels, discover: true);
      await matcher.primeGuide();
    } catch (e) {
      debugPrint('Sports warmup: ${e.runtimeType}');
    }
  }

  /// Fetches the day's events into [SportsService]'s cache while the viewer is
  /// still on Live TV, so opening the hub matches games it already has instead
  /// of downloading them first. The service caches per league and day, drops
  /// the request when that cache is still fresh, and the hub's own load reuses
  /// the same entries.
  Future<void> _warmSportsEvents() async {
    try {
      await _playlistManager.whenRestored;
      final leagues = savedSportsLeagues(_storage);
      if (leagues.isEmpty) return;
      await SportsService.instance.gamesForDay(leagues, DateTime.now());
    } catch (e) {
      // Scores are optional here: a failed prefetch just leaves the hub to
      // fetch them on open, exactly as before.
      debugPrint('Sports event warmup: ${e.runtimeType}');
    }
  }

  /// Loads the pinned Live Sports category once the guide work has finished.
  ///
  /// It is the slowest Live TV entry — it reads the guide and runs the matcher
  /// before it can name a single row — and it used to begin that work when the
  /// viewer opened it, behind "Looking for live games...". Starting it here
  /// puts the wait somewhere nobody is watching, and after the preload and the
  /// sports index rather than in front of them. Opening the category still
  /// refreshes it (its rows age out after two minutes); this only means the
  /// first open has rows to draw.
  Future<void> _warmLiveSports() async {
    try {
      if (savedSportsLeagues(_storage).isEmpty) return;
      await LiveSportsChannels.instance.refresh(
        storage: _storage,
        playlist: _playlistManager,
        epg: _epgService,
      );
    } catch (e) {
      // Optional: a failed warm-up leaves the category to load on open.
      debugPrint('Live sports warmup: ${e.runtimeType}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_bootstrapError != null) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline,
                      color: Colors.white70, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    tr('Startup failed:\n{bootstrapError}',
                        {'bootstrapError': _bootstrapError}),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _bootstrap, child: Text(tr('Retry'))),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // Keep the initial splash outside MultiProvider: bootstrap has not yet assigned the late
    // service fields when the first frame builds. The splash only needs local widget state.
    if (!_ready && !_newUserPromptPending) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: const Color(0xFF171D25),
          body: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            // The app's own mark, not a Material glyph: the splash is the
            // first thing a TV shows, and a generic TV icon there read as a
            // different app than the one in the launcher.
            Image.asset('assets/icon/logo_transparent.png',
                height: 88, fit: BoxFit.contain),
            const SizedBox(height: 20),
            const Text(AppConstants.appName,
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w500)),
            const SizedBox(height: 20),
            Text(_splashStatus,
                style: const TextStyle(color: Colors.white70, fontSize: 14)),
          ])),
        ),
      );
    }

    // Everything below only ever becomes reachable after
    // `_playlistManager.init()` (which itself runs after every `late
    // final` service field above is assigned) has already completed —
    // `_newUserPromptPending` is only ever
    // set true later in `_bootstrap()`, well past that point — so
    // referencing all of them in this MultiProvider is genuinely safe here,
    // unlike in the splash branch above.
    return MultiProvider(
      providers: [
        Provider<StorageService>.value(value: _storage),
        Provider<CatalogDatabase>.value(value: _catalogDb),
        ChangeNotifierProvider<AppPreferences>.value(value: _preferences),
        ChangeNotifierProvider<PlaylistManager>.value(value: _playlistManager),
        ChangeNotifierProvider<EpgService>.value(value: _epgService),
        ChangeNotifierProvider<PlaybackService>.value(value: _playbackService),
        ChangeNotifierProvider<AppUpdateService>.value(
            value: _appUpdateService),
        Provider<CloudSyncService>.value(value: _cloudSync),
      ],
      child: _buildReadyContent(context),
    );
  }

  /// Watch press on the kickoff banner (touch devices only). With a player
  /// already fullscreen, switch its channel instead of stacking a second
  /// player route. Otherwise open the player on the matched channel.
  void _watchKickoff(KickoffReminder reminder) {
    final channel = reminder.channel;
    if (channel == null) return;
    final playback = _playbackServiceInstance;
    if (playback != null && playback.isFullscreenActive) {
      unawaited(playback.play(channel));
      return;
    }
    final navigator = _navigatorKey.currentState;
    if (navigator != null) {
      unawaited(PlayerScreen.open(navigator, channel, game: reminder.game));
    }
  }

  Widget _buildReadyContent(BuildContext context) {
    if (_newUserPromptPending) {
      return WelcomeAddPlaylistScreen(onRespond: _respondToNewUserPrompt);
    }

    return Consumer<AppPreferences>(
      builder: (context, prefs, _) {
        return MaterialApp(
          title: AppConstants.appName,
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: _scaffoldMessengerKey,
          navigatorKey: _navigatorKey,
          navigatorObservers: [
            appRouteObserver,
            // Leaving the player or Settings ends the editing session, so the
            // store is updated now instead of on the next 60-second tick.
            _CloudSyncFlushObserver(
                () => _cloudSyncInstance?.flush() ?? Future.value()),
          ],
          // Flutter's own widget strings (text-selection menu, tooltips)
          // follow the app language, not the device's (see L10n).
          locale: L10n.locale,
          supportedLocales: L10n.supportedLocales,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          // Renders above the Navigator's own output rather than inside
          // it, so the hold-Right-to-resume gesture and reminder text
          // work from any screen instead of only the one route they
          // happened to be built into (see LiveResumeHint's doc
          // comment).
          builder: (context, child) => Stack(
            children: [
              if (child != null) child,
              PreviewPipLauncher(navigatorKey: _navigatorKey),
              LiveResumeHint(navigatorKey: _navigatorKey),
              KickoffBanner(
                reminders: KickoffReminders.instance,
                // KickoffReminders clears itself when Settings turns reminders
                // off; only the observable hub pref belongs here.
                hidden: prefs.hideSports,
                isTelevision: prefs.isTelevision,
                suspended: MultiviewScreen.active,
                onWatch: _watchKickoff,
              ),
            ],
          ),
          // The selected app palette controls appearance independently of system light/dark
          // mode.
          theme: buildAppTheme(prefs.palette,
              instantPageTransitions: prefs.isTelevision,
              surfaceStyle: prefs.surfaceStyle),
          themeAnimationDuration: Duration.zero,
          home: Builder(
            builder: (context) {
              // Preserve the saved namespace across upgrades; language changes remount home.
              return TvHomeScreen(
                  key:
                      ValueKey('${_storage.getActiveViewerId()}|${L10n.code}'));
            },
          ),
        );
      },
    );
  }
}

/// Flushes pending cloud-sync changes when a route closes. Leaving the player
/// or Settings ends the editing session, so the store is updated now instead
/// of on the next 60-second tick; a round with nothing new costs no request.
class _CloudSyncFlushObserver extends NavigatorObserver {
  _CloudSyncFlushObserver(this._flush);

  final Future<void> Function() _flush;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    unawaited(_flush());
  }
}
