import '../models/sports_favorites_filter.dart';
import 'dart:math' as math;
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import '../utils/sports_automatic_scope.dart';
import '../utils/sports_browse_selection.dart';
import '../widgets/sports_schedule_panel.dart';
import '../widgets/sports_event_controls.dart';
import '../services/sports_standings_service.dart';
import '../widgets/sports_panel.dart';
import '../utils/guarded_dialog.dart';
import '../widgets/sports_details_panel.dart';
import '../models/sports_channel_filters.dart';
import 'sports_teams_screen.dart';
import '../utils/sports_coverage_models.dart';
import '../widgets/sports_feed_diagnostics.dart';
import '../utils/open_multiview.dart';
import '../utils/interface_colors.dart';
import '../widgets/tv_preview_remote_navigation.dart';
import '../utils/formula_one.dart';
import '../widgets/sports_header_controls.dart';
import '../widgets/sports_hub_layout.dart';
import '../widgets/sports_hero_details.dart';
import '../widgets/sports_preview_agenda.dart';
import '../widgets/sports_toolbar_navigation.dart';
import '../utils/sports_time_filter.dart';
import '../utils/sports_team_feeds.dart';
import '../utils/sports_scroll_anchor.dart';
import '../utils/sports_calendar.dart';
import '../services/sports_match_session.dart';
import '../services/sports_match_batch_plan.dart';
import '../services/sports_board_sync.dart';
import '../services/sports_browse_cache.dart';
import '../utils/sports_guide_coverage.dart';
import '../utils/sports_channel_filter.dart';
import '../widgets/iptv_bottom_bar.dart';
import '../widgets/sports_channel_picker.dart';
import '../widgets/settings_scaffold.dart';
import '../widgets/channel_now_label.dart';
import '../utils/sports_presentation.dart';
import '../utils/sports_odds_presentation.dart';
import '../widgets/sports_filter_picker.dart';
import '../widgets/sports_refresh_control.dart';
import '../widgets/sports_replays_panel.dart';

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'package:provider/provider.dart';
import '../models/channel.dart';
import '../models/sports.dart';
import '../models/sports_progress.dart';
import '../widgets/sports_activity_status.dart';
import '../models/surface_style.dart';
import '../services/app_preferences.dart';
import '../services/epg_service.dart';
import '../services/playback_service.dart';
import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';
import '../services/sports_match_inputs.dart';
import '../services/sports_channel_attempts.dart';
import '../services/sports_feed_queue.dart';
import '../services/sports_supplement_service.dart';
import '../services/sports_follows.dart';
import '../services/sports_service.dart';
import 'sports_team_mapping_screen.dart';
import '../services/storage_service.dart';
import '../utils/sports_fixture_presentation.dart';
import '../utils/time_format.dart';
import '../utils/route_observer.dart';
import '../utils/tv_theme.dart';
import '../widgets/preview_player_controls.dart';
import '../widgets/hold_to_activate.dart';
import '../widgets/live_resume_hint.dart';
import '../widgets/player_controls.dart';
import '../widgets/sports_widgets.dart';

import 'player_screen.dart';
import 'sports_live_list_screen.dart';

import 'sports_league_manager_screen.dart';
import '../l10n/l10n.dart';

/// Sports events, replays and highlights with shared preview playback. Apply sport,
/// league, time and channel filters; resolve channel suggestions through
/// SportsChannelMatcher. Explicit remote navigation keeps lazy event rows and toolbar
/// controls reachable.
class SportsScreen extends StatefulWidget {
  const SportsScreen(
      {super.key,
      this.supplement,
      this.scores,
      this.clock,
      this.standings,
      this.onChooseChannel,
      this.selectionTitle});

  /// Selection-only browse: reuse the Sports Hub without creating a preview.
  final Future<void> Function(Channel)? onChooseChannel;
  final String? selectionTitle;

  /// Allows offline integration tests to exercise supplemental event arrivals.
  final SportsSupplementService? supplement;
  final SportsService? scores;

  /// Deterministic foreground/resume expiry tests; production uses wall time.
  final DateTime Function()? clock;
  final SportsStandingsService? standings;

  @override
  State<SportsScreen> createState() => _SportsScreenState();
}

class _Section {
  _Section(this.id, this.label, this.games);
  final String id;
  final String label;
  final List<SportsGame> games;
  bool get isMyTeams => id == 'my-teams';

  /// Card identity for focus nodes and widget keys. The My Teams row
  /// duplicates the sport rows' cards, so its cards need their own focus
  /// nodes; every other row keeps the plain game key that navigation and
  /// tests already use.
  String cardKey(SportsGame game) => isMyTeams
      ? 'my-teams:${SportsChannelPicks.eventKey(game)}'
      : SportsChannelPicks.eventKey(game);
  late final cardIndices = {
    for (final (index, game) in games.indexed)
      ValueKey('card-${cardKey(game)}'): index,
  };
}

class _SportsScreenState extends State<SportsScreen>
    with RouteAware, WidgetsBindingObserver {
  late final StorageService _storage;
  late final SportsChannelMatcher _matcher;
  late SportsChannelPicks _picks;
  /// The stored picks JSON [_picks] was parsed from. A poll compares it before
  /// rebuilding the object, so an unchanged poll keeps the same instance and
  /// the match session can reuse every event's encoded identity.
  String? _picksSource;
  /// The raw score rows the board was last merged from. A poll that hands back
  /// these same objects cannot have changed a field, so neither the merge nor
  /// the rebuild is repeated.
  List<SportsGame> _scoreRows = const [];
  late SportsFollows _follows;
  SportsFavoritesFilter _favoritesFilter = SportsFavoritesFilter.all;
  SportsFavoritesFilter _browseFavoritesFilter = SportsFavoritesFilter.all;
  bool get _onlyFavorites => _favoritesFilter.isFiltered;
  final _toolbarKey = GlobalKey();

  late List<SportsLeague> _leagues;
  late List<SportsLeague> _eventLeagues;
  late List<SportsLeague> _favoriteFeeds;
  late List<SportsLeague> _favoriteScheduleFeeds;
  /// Schedule follows the same shown list as Events: it used to offer every
  /// competition in the catalogue whatever the league list had hidden.
  List<SportsLeague> get _allScheduleFeeds =>
      _leagues.where(supportsSportsSchedule).toList();
  bool _isFavoriteGame(SportsGame game) =>
      _favoritesFilter.isFiltered && _follows.involves(game);
  /// Leagues with at least one followed club, whether or not the league is
  /// shown. A club is followed on its own: its league is fetched so its games
  /// exist, but only that club's games reach the board.
  List<SportsLeague> get _followedFeeds => {
        for (final team in _follows.teams)
          if (sportsLeagueById(team.leagueId) case final league?)
            league.id: league,
      }.values.toList();

  List<SportsLeague> _feedsFor(SportsFavoritesFilter filter) =>
      filter.isFiltered ? _followedFeeds : const [];

  void _updateFavoriteFeeds() {
    _favoriteFeeds = _feedsFor(_favoritesFilter);
    _favoriteScheduleFeeds = _feedsFor(_browseFavoritesFilter)
        .where(supportsSportsSchedule)
        .toList();
  }

  String? _leagueFilter;
  String? _sportFilter;
  String? _browseSport, _browseLeague;
  bool _leaving = false;
  int _dayOffset = 0;

  /// Empty day with one league picked: that league's next game (from
  /// [SportsService.nextGameStart]), offered as a jump. Null = none found.
  DateTime? _nextGame;
  bool _nextGameLooked = false;
  bool _hideScores = false;
  bool _hideMyTeamsScores = false;
  bool _showOdds = true;
  SportsChannelFilter _channelFilter = SportsChannelFilter.possible;
  bool get _withChannel => _channelFilter != SportsChannelFilter.all;
  /// Events with an answer: the session's completed checks plus saved picks
  /// that still resolve. A mapped board is finished work, not "not all
  /// checked", and the batch plan reads the same set.
  Set<String> get _checkedGames => {
        ..._matchSession.checked,
        for (final game in _games)
          if (_answeredByPick(context.read<PlaylistManager>(), game))
            _gameKey(game),
      };
  /// Status-line count of answered cards, including stale answers being
  /// silently refreshed and mapped cards, so a mid-pass rebuild never reports
  /// "not all checked".
  int get _answeredGameCount {
    final playlist = context.read<PlaylistManager>();
    return _games
        .where((g) =>
            _matchSession.wasCompleted(_gameKey(g)) ||
            _answeredByPick(playlist, g))
        .length;
  }
  String? _channelError, _scoreError;
  final _scoreActivity = ValueNotifier<SportsWorkProgress?>(null);
  final _channelActivity = ValueNotifier<SportsWorkProgress?>(null);
  final _channelStage = ValueNotifier<SportsWorkStage?>(null);
  final _moreEventsActivity = ValueNotifier<bool>(false);
  final _activityReason = ValueNotifier<String>('Loading sports');
  final _pullActivity = ValueNotifier<String?>(null);
  // A card is pending only until this event has ever completed a check. An
  // aged result being refreshed keeps its channels; treating "due again" as
  // "not checked" used to flash every live card back to a spinner each time
  // its five-minute memory ran out. See SportsMatchSession.wasCompleted.
  bool _pending(SportsGame g) => !_matchSession.wasCompleted(_gameKey(g));
  void _onChannelActivity() {
    // Only stage changes notify visible card footers. Per-entry counters never
    // rebuild the grid, player or every pending card.
    _channelStage.value = _channelActivity.value?.stage;
  }

  bool get _showPendingChannels =>
      (_loading || _matching) && _channelError == null;
  /// The live channel a saved pick names, or null when there is no pick or the
  /// playlists no longer carry that channel.
  Channel? _pickChannel(PlaylistManager playlist, SportsGame game) {
    final id = _picks.channelIdFor(game);
    return id == null ? null : playlist.liveChannelById(id);
  }

  Channel? _mappedChannel(SportsGame g) =>
      _pickChannel(context.read<PlaylistManager>(), g);

  /// Which mapped feed this fixture plays, remembered for the session only.
  ///
  /// Deliberately not a game pick: a pick outranks team feeds everywhere
  /// (`channelIdFor`), so saving one here would freeze the fixture against a
  /// later re-mapping and against the in-play feed swap.
  final _feedChoices = <String, String>{};

  Channel? _chosenFeed(SportsGame game) {
    final id = _feedChoices[_gameKey(game)];
    return id == null ? null : context.read<PlaylistManager>().liveChannelById(id);
  }

  bool _isMappedFeed(SportsGame game, Channel channel) =>
      channel.id == _picks.teamFeedFor(game, game.home) ||
      channel.id == _picks.teamFeedFor(game, game.away);

  /// The team whose saved channel [channel] is, when this game's mapping is
  /// what put it there.
  SportsTeam? _mappedTeamFor(SportsGame game, Channel channel) {
    if (_picks.teamFeedFor(game, game.home) == channel.id) return game.home;
    if (_picks.teamFeedFor(game, game.away) == channel.id) return game.away;
    return null;
  }

  /// Two mapped feeds and no answer yet: nothing is decided, so the card and
  /// the hero say so instead of presenting the home team's feed as the answer
  /// the viewer gave.
  bool _awaitingFeed(SportsGame game) =>
      _chosenFeed(game) == null && _mappedFeeds(game) != null;

  /// Both sides of a fixture mapped to different live channels. Opening such a
  /// game plays nothing until the viewer says which feed they want, so the home
  /// team's channel is never chosen for them. A pick for this fixture answers
  /// the question already.
  ({Channel home, Channel away})? _mappedFeeds(SportsGame game) {
    if (_picks.gamePickFor(game) != null) return null;
    return mappedTeamFeeds(game, _picks, context.read<PlaylistManager>());
  }

  /// An event whose answer is already known without scoring: a saved pick that
  /// still resolves to a live channel. Unlike `_matchSession.checked` this
  /// survives a restart, a guide revision and the 60-minute browse window,
  /// which is exactly the reload the viewer notices.
  bool _answeredByPick(PlaylistManager playlist, SportsGame game) =>
      _pickChannel(playlist, game) != null;

  /// True when every fixture on the board already has an answer. Discovery
  /// exists to bind programmes for cards that have none, so it is skipped
  /// entirely rather than costing a whole-day scan (Phase 2, discovery gate).
  bool _boardAnswered() {
    final visible = _visibleGames;
    if (visible.isEmpty) return false;
    final answered = _checkedGames;
    return visible.every((g) => answered.contains(_gameKey(g)));
  }

  bool _acceptsChannel(SportsGame g) =>
      _mappedChannel(g) != null ||
      _channelFilter.accepts(_matches[_gameKey(g)] ?? const [],
          pending: _showPendingChannels && _pending(g));
  SportsTimeFilter _timeFilter = SportsTimeFilter.liveAndSoon;
  String _sportsView = 'events';
  bool _sportsPanelOpen = false;
  // Keep the native player mounted when moving between live and guide layouts.
  final _heroKey = GlobalKey(debugLabel: 'sports-hero');
  bool get _events => _sportsView == 'events';
  bool get _schedule => _sportsView == 'schedule';
  final _scheduleBrowse = SportsScheduleBrowseState();
  final _scheduleFocus = FocusNode(debugLabel: 'sports-schedule-entry');
  bool get _standings => _sportsView == 'standings';
  bool get _replays => _sportsView == 'replays';
  final _standingsBrowse = SportsStandingsBrowseState();
  final _standingsFocus = FocusNode(debugLabel: 'sports-standings-entry');
  final _standingsSearchFocus =
      FocusNode(debugLabel: 'sports-standings-search');

  bool _onlineExtras = true;
  bool _backgrounded = false;
  Timer? _listingTimer;
  String? _extraKey;
  Future<void>? _extrasTask;
  List<SportsGame>? _appliedExtras;
  String? _appliedExtrasKey;
  late final _supplement =
      widget.supplement ?? SportsSupplementService.instance;

  // Only leagues the viewer actually shows. Deriving headings from whatever
  // league a loaded game happened to carry let a guide-discovered competition
  // (BBL, KHL, …) sit on Sports without ever being selected or highlighted in
  // the league list.
  List<SportsLeague> get _displayLeagues => {
        for (final league in _leagues) league.id: league,
        if (sportsLeagueById(_leagueFilter ?? '') case final league?)
          league.id: league,
      }.values.toList();

  List<SportsGame> _guideGames = const [];
  int _guidePlaylistRevision = -1;
  Object? _completedGuideDiscovery;
  DateTime? _guideDiscoveryUntil;
  bool _discoveryRestoredFromDisk = false;
  DateTime? _restoredDiscoveryGuideUpdatedAt;
  EpgService? _guideService;
  PlaylistManager? _playlistService;
  DateTime? _seenGuideUpdatedAt;
  int _guideChangeRevisionAtOpen = 0;
  int? _completedDiscoveryRevision;
  SportsBoardDiskKey? _seenDiskKey;
  bool _restoredRecheckPending = false;
  int? _restoredPlaylistRevision;
  Future<void>? _boardRestore;
  final Stopwatch _screenOpen = Stopwatch();
  /// Only leagues the viewer shows may reach the listings. Extra schedules
  /// used to invent `tsdb:` competitions with no row in the league list, and
  /// rugby's live feed reports per-competition slugs (`rugby.12`) rather than
  /// the `rugby.live` id that is actually switched on.
  bool _shownLeague(SportsLeague league, Set<String> shown) =>
      shown.contains(league.id) ||
      (shown.contains('rugby.live') && league.id.startsWith('rugby.'));

  List<SportsGame> _withGuideGames(List<SportsGame> games, DateTime day) {
    final shown = {for (final league in _displayLeagues) league.id};
    final listed = [
      for (final game in games)
        // A followed club is shown on its own, so its league need not be in the
        // list: the league is only fetched to carry that club's games.
        if (_shownLeague(game.league, shown) || _follows.involves(game)) game,
    ];
    final merged = mergeSportsGuideCoverage([
      ...listed.where((g) =>
          !g.isGuideEvent &&
          (!g.league.espnPath.startsWith('rugby/') || g.isLive)),
    ], [
      if (sportsCalendarDayOffset(_now, day) == 0 &&
          _guidePlaylistRevision ==
              context.read<PlaylistManager>().liveRevision)
        // Guide coverage follows the same selection as every other feed. An
        // unknown league id used to pass unconditionally, which surfaced
        // competitions the viewer never chose; the guide leagues that are
        // meant to be automatic are already in the shown list.
        ..._guideGames.where((g) =>
            g.end?.isAfter(_now) == true &&
            _eventLeagues.any((l) => l.id == g.league.id)),
    ]);
    // An NFL Sunday already carries RedZone: one card for the channel itself,
    // beside the games it is flipping between.
    final redZone = _redZoneCard(day);
    return redZone == null ? merged : [redZone, ...merged];
  }

  /// True when [next] differs from [current] by length or object identity.
  /// Identical game objects cannot differ in a field, which is what lets a
  /// poll skip re-merging and rebuilding a board that has not moved.
  static bool _replacedGames(List<SportsGame> next, List<SportsGame> current) {
    if (next.length != current.length) return true;
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], current[i])) return true;
    }
    return false;
  }

  List<SportsGame> _withExtras(List<SportsGame> games, DateTime day) =>
      _withGuideGames(
          !_onlineExtras
              ? games
              : mergeSupplementGames(
                      games, _supplement.cachedGamesForDay(_eventLeagues, day))
                  .map(_supplement.enrichCached)
                  .toList(),
          day);

  void _loadExtras(DateTime day) {
    if (!_onlineExtras ||
        _backgrounded ||
        _covered ||
        _sportsPanelOpen ||
        !_events ||
        _indexedPlaylistRevision < 0) {
      return;
    }
    final key =
        '${day.toIso8601String()}:${_eventLeagues.map((l) => l.id).join(',')}';
    if (_extraKey == key && _extrasTask != null) return;
    _extraKey = key;
    _moreEventsActivity.value = true;
    _extrasTask = () async {
      bool cancelled() =>
          !mounted ||
          _backgrounded ||
          _covered ||
          _sportsPanelOpen ||
          !_onlineExtras ||
          !_events ||
          _extraKey != key;
      void applyExtras() {
        if (cancelled()) return;
        final extra = _supplement.cachedGamesForDay(_eventLeagues, day);
        if (_appliedExtrasKey == key && identical(_appliedExtras, extra)) {
          return;
        }
        if (extra.isEmpty && _appliedExtras == null) return;
        _appliedExtras = extra;
        _appliedExtrasKey = key;
        setState(() => _games = _withGuideGames(
            mergeSupplementGames(
                    _games
                        .where((g) => supportsSportsScoreboard(g.league))
                        .toList(),
                    extra)
                .map(_supplement.enrichCached)
                .toList(),
            day));
        unawaited(_rematch(null, 'Auto · new events'));
      }

      await Future.wait([
        () async {
          await _supplement.warmMotorsport(_eventLeagues, cancelled: cancelled);
          applyExtras();
        }(),
        () async {
          await _supplement.warmBroadcasts(_games, cancelled: cancelled);
          if (cancelled()) return;
          final enriched = _games.map(_supplement.enrichCached).toList();
          String listingKey(SportsGame g) =>
              g.onlineBroadcasts.map((b) => b.evidenceKey).join('~');
          if (enriched.indexed
              .any((e) => listingKey(e.$2) != listingKey(_games[e.$1]))) {
            setState(() => _games = enriched);
            unawaited(_rematch(null, 'Auto · listings'));
          }
          await _supplement.gamesForDay(_eventLeagues, day,
              cancelled: cancelled);
          applyExtras();
        }(),
      ]);
    }()
        .whenComplete(() {
      if (mounted && _extraKey == key) {
        _extrasTask = null;
        _moreEventsActivity.value = false;
      }
    });
  }

  void _queueListings(SportsGame game) {
    _listingTimer?.cancel();
    if (!_onlineExtras || game.isGuideEvent) return;
    _listingTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted &&
          !_covered &&
          !_backgrounded &&
          !_sportsPanelOpen &&
          _events) {
        unawaited(_onlineMatches(game));
      }
    });
  }

  final _listingRequests = <String, Future<List<ChannelMatch>>>{};
  Future<List<ChannelMatch>> _pickerMatches(SportsGame game) async {
    final scope = _matchScope;
    await _rematch();
    if (!_currentMatchScope(scope)) return const [];
    if (_onlineExtras && !game.isGuideEvent) return _onlineMatches(game);
    return _matches[_gameKey(game)] ?? const [];
  }

  Future<List<ChannelMatch>> _onlineMatches(SportsGame game) {
    final key = _gameKey(game);
    return _listingRequests[key] ??= _fetchOnlineMatches(game)
        .catchError((Object _) => _matches[key] ?? const <ChannelMatch>[])
        .whenComplete(() {
      _listingRequests.remove(key);
    });
  }

  Future<List<ChannelMatch>> _fetchOnlineMatches(SportsGame game) async {
    final key = _gameKey(game), scope = _matchScope;
    final fixture = SportsChannelMatcher.matchingIdentity(game, _picks,
        includeBroadcasts: false);
    final listings = await _supplement.broadcastsFor(game,
        cancelled: () =>
            !_currentMatchScope(scope) || !_onlineExtras || _backgrounded);
    if (!_currentMatchScope(scope) || !_onlineExtras) {
      return _matches[key] ?? const [];
    }
    if (listings.isEmpty) {
      // Reopening immediately after a pick must also receive the completed
      // local check, even when no online provider has additional evidence.
      await _rematch();
      return _currentMatchScope(scope) ? _matches[key] ?? const [] : const [];
    }
    final current = _games.where((g) => _gameKey(g) == key).firstOrNull;
    if (current == null ||
        fixture !=
            SportsChannelMatcher.matchingIdentity(current, _picks,
                includeBroadcasts: false)) {
      return const [];
    }
    final enriched = current.withOnlineBroadcasts(listings);
    if (SportsChannelMatcher.matchingIdentity(current, _picks) !=
        SportsChannelMatcher.matchingIdentity(enriched, _picks)) {
      setState(() => _games = [
            for (final g in _games)
              if (_gameKey(g) == key) enriched else g,
          ]);
    }
    // Online enrichment shares the same serialized, input-validated commit
    // path as guide/score updates. Never replace the entire day from a stale
    // standalone enrichment request.
    await _rematch();
    return _currentMatchScope(scope) ? _matches[key] ?? const [] : const [];
  }

  var _matchSession = SportsMatchSession();
  /// Guide version last handed to [_matchSession], used to ask the guide which
  /// channels changed since then instead of invalidating every card.
  Object? _syncedGuideVersion;
  bool _targetedGuideRecheck = false;
  void _setMatchSession(SportsMatchSession session) {
    _matchSession = session;
    _syncedGuideVersion = null;
    _targetedGuideRecheck = false;
  }
  Object get _guideVersion {
    // Evidence revisions only: a refresh that changes nothing (same
    // programmes) must not invalidate coverage, even though lastUpdated
    // advances. Freshness across restarts still keys the browse cache.
    final guide = context.read<EpgService>();
    return (guide.changeRevision, guide.currentGuideRevision);
  }

  Object get _browseCacheKey => (
        _storage,
        _preferredPlaylistId,
        context.read<PlaylistManager>(),
        context.read<EpgService>(),
        widget.scores ?? SportsService.instance,
        _supplement,
        _matcher,
        _onlineExtras,
        _storage.getActiveViewerId(),
        _day,
        context.read<PlaylistManager>().liveRevision,
      );

  bool _restoreRecentMatches() {
    final cached = SportsBrowseCache.shared.read(_browseCacheKey, _now);
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint(
          'IPTV_SPORTS restore hit=${cached != null} guide=$_guideVersion');
    }
    if (cached == null) return false;
    _setMatchSession(cached.restoreSession(at: _now));
    final playlistRevision = context.read<PlaylistManager>().liveRevision;
    // The channel index belongs to the playlist, not the guide. A guide refresh
    // leaves the catalogue it was built from usable, so the next pass rechecks
    // evidence without indexing every channel again first.
    _indexedPlaylistRevision = playlistRevision;
    // A guide refresh no longer costs the board: the completed matches stay
    // on screen, updateInputs marks them stale, and the next pass rechecks
    // them in the background. Only cards discovered *from* the old guide are
    // dropped - their evidence is the thing that changed.
    if (cached.guideVersion != _guideVersion) return true;
    _guideGames = cached.guideGames;
    _guidePlaylistRevision = playlistRevision;
    _lastMatchSignature = cached.signature;
    // The snapshot's guide events came from a completed scan for this exact
    // playlist and guide revision, so returning to the hub does not rescan
    // the day to learn the same event list.
    _completedGuideDiscovery = cached.guideDiscovery;
    _guideDiscoveryUntil = cached.guideDiscoveryUntil;
    return true;
  }

  static String _diskDayKey(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  SportsBoardDiskKey _diskBoardKey() {
    final playlist = context.read<PlaylistManager>();
    final channels = SportsChannelMatcher.matchChannels(playlist,
        preferredId: _preferredPlaylistId);
    final catalogueFingerprint =
        SportsChannelMatcher.catalogueFingerprint(playlist, channels);
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint('IPTV_SPORTS disk_key fp=$catalogueFingerprint '
          'n=${channels.length} rev=${playlist.liveRevision}');
    }
    return SportsBoardDiskKey(
      day: _diskDayKey(_day),
      preferredPlaylistId: _preferredPlaylistId,
      viewerId: _storage.getActiveViewerId(),
      onlineExtras: _onlineExtras,
      catalogueFingerprint: catalogueFingerprint,
      guideUpdatedAt: _storage.getEpgLastUpdated(),
    );
  }

  bool _sameInstant(DateTime? a, DateTime? b) =>
      a?.millisecondsSinceEpoch == b?.millisecondsSinceEpoch;

  bool _restoredDiscoveryStillCurrent() {
    if (!_discoveryRestoredFromDisk) return false;
    if (!_sameInstant(
        _storage.getEpgLastUpdated(), _restoredDiscoveryGuideUpdatedAt)) {
      return false;
    }
    final until = _guideDiscoveryUntil;
    return until != null && _now.isBefore(until);
  }

  Object? _guideDiscoveryMarker() {
    final revision = context.read<PlaylistManager>().liveRevision;
    final until = _guideDiscoveryUntil;
    if (_completedGuideDiscovery != null &&
        _completedDiscoveryRevision == revision &&
        until != null &&
        _now.isBefore(until)) {
      return (revision, _guideVersion);
    }
    if (_completedGuideDiscovery != null) return _completedGuideDiscovery;
    if (_restoredDiscoveryStillCurrent()) return (revision, _guideVersion);
    return null;
  }

  /// A guide refresh changes the persisted refresh time. Clear the saved board
  /// at once, and drop restored cards that came from the old guide.
  void _onGuideServiceChanged() {
    if (!mounted) return;
    final current = _storage.getEpgLastUpdated();
    if (_sameInstant(current, _seenGuideUpdatedAt)) return;
    _seenGuideUpdatedAt = current;
    _seenDiskKey = _diskBoardKey();
    _restoredRecheckPending = false;
    SportsBrowseCache.shared.clearDisk();
    _completedGuideDiscovery = null;
    _completedDiscoveryRevision = null;
    _guideDiscoveryUntil = null;
    if (!_discoveryRestoredFromDisk) return;
    _discoveryRestoredFromDisk = false;
    _restoredDiscoveryGuideUpdatedAt = null;
    _guideGames = const [];
    _guidePlaylistRevision = -1;
    if (mounted) setState(() {});
  }

  /// A playlist edit, enable toggle or channel-list count change clears the
  /// saved board. The key deliberately ignores transient channel swaps from
  /// the live probe; those are rechecked in the background instead.
  void _onPlaylistServiceChanged() {
    if (!mounted) return;
    _clearDiskIfKeyChanged();
  }

  void _clearDiskIfKeyChanged() {
    final previous = _seenDiskKey;
    if (previous == null || !mounted) return;
    final current = _diskBoardKey();
    if (current.sameAs(previous)) return;
    _seenDiskKey = current;
    _restoredRecheckPending = false;
    SportsBrowseCache.shared.clearDisk();
  }

  /// Restores the previous completed board after the playlist catalogue is
  /// ready, without waiting for feeds or the guide preload. The normal pass
  /// then rechecks it silently in the background.
  Future<void> _restoreDiskBoard() async {
    final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    try {
      final playlist = context.read<PlaylistManager>();
      await playlist.whenRestored;
      if (!mounted || !_events) return;
      await playlist.ensureLiveChannelsLoaded();
      if (!mounted || !_events) return;
      final diskKey = _diskBoardKey();
      final snapshot = await SportsBrowseCache.shared.restoreFromDisk(
          key: diskKey,
          now: _now,
          channelById: playlist.liveChannelById,
          catalogue: playlist.liveRevision);
      if (snapshot == null || !mounted || !_events) return;
      _seenDiskKey = diskKey;
      // A route opened while the disk read was in flight may already have a
      // newer in-memory board. Never replace that with an older file.
      if (SportsBrowseCache.shared.read(_browseCacheKey, _now) != null) return;
      final restored = snapshot.restoreSession(
          at: _now, catalogue: playlist.liveRevision);
      final guideGames = snapshot.guideGames;
      final boardGames = snapshot.boardGames;
      setState(() {
        _setMatchSession(restored);
        // The worker has not been prepared in this process yet. Leave the
        // revision unset so the background pass rebuilds its index; restored
        // cards stay visible meanwhile.
        _indexedPlaylistRevision = -1;
        _guidePlaylistRevision = playlist.liveRevision;
        _guideGames = guideGames;
        _completedGuideDiscovery = null;
        _completedDiscoveryRevision = null;
        _guideDiscoveryUntil = snapshot.guideDiscoveryUntil;
        _discoveryRestoredFromDisk = snapshot.guideDiscovery != null;
        _restoredDiscoveryGuideUpdatedAt = snapshot.guideUpdatedAt;
        if (_games.isEmpty && boardGames.isNotEmpty) {
          _games = List<SportsGame>.of(boardGames);
        } else if (boardGames.isNotEmpty) {
          _games = _withGuideGames(
              _games.where((g) => !g.isGuideEvent).toList(growable: false),
              _day);
        }
      });
      _syncMatchInputs();
      // Same inputs as the restored answers, but every answer is due, so the
      // normal pass runs silently instead of showing a loading pass. A later
      // guide init revision bump does not turn that recheck into a spinner.
      _lastMatchSignature = _matchingSignature(_matchScope);
      _restoredRecheckPending = true;
      _restoredPlaylistRevision = playlist.liveRevision;
      if (audit != null) {
        debugPrint('IPTV_SPORTS disk_restored events=${_games.length} '
            'guide=${_guideGames.length} checked=${_checkedGames.length} '
            'read_ms=${audit.elapsedMilliseconds} '
            'open_ms=${_screenOpen.elapsedMilliseconds}');
      }
      if (mounted) {
        _ensureInitialFocus();
        setState(() {});
      }
    } catch (error) {
      if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
        debugPrint('IPTV_SPORTS disk_restore_failed ${error.runtimeType}');
      }
    }
  }

  /// Publish phone/other-TV mapping from household sync as stale answers, so
  /// the card shows channels at once and the normal pass checks them.
  bool _applySharedBoardMapping(PlaylistManager playlist) {
    if (_games.isEmpty) return false;
    final rows = SportsBoardSync.matchesFor(
      _storage,
      day: _day,
      games: _games,
      picks: _picks,
      now: _now,
      channelById: playlist.liveChannelById,
      channels: SportsChannelMatcher.matchChannels(playlist),
    );
    if (rows.isEmpty) return false;
    final accepted = <String, List<ChannelMatch>>{};
    for (final game in _games) {
      final key = _gameKey(game);
      if (_matchSession.wasCompleted(key)) continue;
      final mapped = rows[key];
      if (mapped == null || mapped.isEmpty) continue;
      final rejected = _picks.rejectedKeysFor(game);
      final filtered = mapped
          .where((m) =>
              !sportsChannelRejected(rejected, m.channel.id, m.programme) &&
              playlist.isSearchedInSports(m.channel.playlistId))
          .toList();
      if (filtered.isNotEmpty) accepted[key] = filtered;
    }
    if (accepted.isEmpty) return false;
    final applied = _matchSession.apply(
        accepted, _matchSession.identities, playlist.liveRevision, _now,
        complete: true);
    if (applied) _matchSession.markRechecksDue();
    return applied;
  }

  Future<void> _saveSharedBoardMap() async {
    if (_games.isEmpty || _matchSession.completedCount == 0) return;
    await SportsBoardSync.write(_storage,
        day: _day,
        games: _games,
        matches: _matches,
        picks: _picks,
        now: _now);
  }

  List<SportsGame> _gameData = const [];
  bool _hasF1 = false;
  List<SportsGame> get _games => _gameData;
  set _games(List<SportsGame> value) {
    if (!listEquals(_gameData, value)) {
      _gameData = value;
      _hasF1 = value.any(isFormulaOne);
    }
    _syncMatchInputs();
  }

  DateTime get _now => widget.clock?.call() ?? DateTime.now();
  void _syncMatchInputs() {
    final guide = context.read<EpgService>();
    final version = _guideVersion;
    final previous = _syncedGuideVersion;
    final versionChanged = previous != null && previous != version;
    final changed =
        versionChanged ? guide.guideChannelsChangedSince(previous) : null;
    if (versionChanged) _targetedGuideRecheck = changed != null;
    _syncedGuideVersion = version;
    _matchSession.updateInputs(
        _games, _picks, context.read<PlaylistManager>().liveRevision, _now,
        evidenceVersion: version, changedGuideChannels: changed);
  }
  Map<String, List<ChannelMatch>> get _matches => _matchSession.matches;
  final _matchWork = SportsMatchWork();
  Object? _lastMatchSignature;
  DateTime? _lastProgressSnapshot;
  int _indexedPlaylistRevision = -1;

  /// Sports options: 'small', 'standard' or 'large' game cards.
  String _cardSize = 'standard';

  /// Sports options: the playlist matched first, or null for the one
  /// being browsed.
  String? _preferredPlaylistId;
  bool _loading = true;
  bool _matching = false;
  String? _error;
  int _loadToken = 0;

  final _heroFocus = ValueNotifier<SportsGame?>(null);
  SportsGame? get _heroGame => _heroFocus.value;
  set _heroGame(SportsGame? game) => _heroFocus.value = game;
  Timer? _pollTimer;
  Timer? _returnRefresh;
  DateTime? _lastLoadStarted;
  DateTime? _lastLoadCompleted;
  bool _covered = false;
  final _viewActive = ValueNotifier<bool>(true);

  /// Android: the game whose channel plays in the hero (Play/Pause on its
  /// card, or back from its fullscreen) — see [_setPreview]. Only counts
  /// while [PlaybackService] still plays [_previewChannel] (see
  /// [_livePreview]); a CH+/CH- zap in the player ends it.
  SportsGame? _previewGame;
  Channel? _previewChannel;

  /// Preview starts/stops run one at a time (see [_setPreview]).
  Future<void> _previewChain = Future.value();
  int _previewSeq = 0;

  /// The "Hold > to resume" pill covered the cards and Standings' table;
  /// hidden for as long as Sports (and anything pushed over it) is open.
  late final VoidCallback _showResumeHint;

  // Focus bookkeeping — see the class doc for the zone model.
  // TV uses one toolbar; portrait places sport/league below the tabs.
  int get _firstRowZone => _narrow ? 2 : 1;
  int get _filterZone => _narrow ? 1 : 0;
  int _zone = 0;
  FocusNode? _lastToolbarFocus;
  String? _focusedSectionId;
  String? _focusedCardKey;
  ({
    String section,
    String key,
    bool heading,
    FocusNode? origin
  })? _pendingRowFocus;
  bool _rowFocusScheduled = false;
  int _rowFocusAttempts = 0;
  int _navigationRevision = 0;
  final _replayPanelKey = GlobalKey<SportsReplaysPanelState>();
  SportsReplaysPanelState? get _guidePanel => _replayPanelKey.currentState;
  bool get _tvNavigation => context.read<AppPreferences>().isTelevision;

  void _focusToolbar() {
    _pendingRowFocus = null;
    _navigationRevision++;
    final last = _lastToolbarFocus;
    if (last != null && sportsFocusAttached(last) && last.canRequestFocus) {
      last.requestFocus();
    } else {
      _chipNode(!_events ? 'view-$_sportsView' : _leagueChipId).requestFocus();
    }
  }

  void _focusEvents() {
    _navigationRevision++;
    final sections = _sections;
    if (sections.isEmpty) {
      _chipNode('refresh').requestFocus();
      return;
    }
    final section =
        sections.where((s) => s.id == _focusedSectionId).firstOrNull ??
            sections.first;
    final index =
        section.games.indexWhere((g) => _gameKey(g) == _focusedCardKey);
    _focusRowCard(section, index < 0 ? 0 : index);
  }

  void _revealItem(BuildContext context) {
    // Both edges matter: keepVisibleAtEnd alone never scrolls back up/left.
    Scrollable.ensureVisible(context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    Scrollable.ensureVisible(context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
  }

  double get _horizontalSectionExtent =>
      _sportHeadingHeight +
      _sportHeadingGap +
      _rowCardHeight +
      6 +
      _sportSectionGap;

  void _focusRowHeading(_Section section) =>
      _focusRowCard(section, 0, heading: true);

  void _focusRowCard(_Section section, int index, {bool heading = false}) {
    if (section.games.isEmpty) return;
    final pending = _pendingRowFocus;
    _pendingRowFocus = (
      section: section.id,
      heading: heading,
      key: section.cardKey(section.games[index.clamp(0, section.games.length - 1)]),
      origin: pending?.origin ?? FocusManager.instance.primaryFocus,
    );
    _rowFocusAttempts = 0;
    _resolveRowFocus();
  }

  void _resolveRowFocus() {
    final pending = _pendingRowFocus;
    if (!mounted || pending == null) return;
    final sections = _sections;
    final row = sections.indexWhere((s) => s.id == pending.section);
    final index = row < 0
        ? -1
        : sections[row]
            .games
            .indexWhere((g) => sections[row].cardKey(g) == pending.key);
    if (index < 0) {
      _pendingRowFocus = null;
      return;
    }
    final node =
        pending.heading ? _chipNode(pending.section) : _cardNode(pending.key);
    if (sportsFocusAttached(node)) {
      _pendingRowFocus = null;
      node.requestFocus();
      _revealItem(node.context!);
      return;
    }
    // Reveal the outer row first, then its horizontal card. Keep the latest
    // requested identity while mounting; additional arrows update this target
    // instead of being consumed without moving anywhere.
    final scroll = _rowScrolls[pending.section];
    if (pending.heading || scroll == null || !scroll.hasClients) {
      if (_verticalScroll.hasClients && !_verticalGames) {
        _verticalScroll.jumpTo((row * _horizontalSectionExtent)
            .clamp(0.0, _verticalScroll.position.maxScrollExtent));
      }
    } else {
      scroll.jumpTo((index * (_rowCardWidth + 12))
          .clamp(0.0, scroll.position.maxScrollExtent));
    }
    if (_rowFocusScheduled) return;
    _rowFocusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rowFocusScheduled = false;
      final latest = _pendingRowFocus;
      if (!mounted || latest == null) return;
      if (FocusManager.instance.primaryFocus != latest.origin ||
          ++_rowFocusAttempts > 3) {
        _pendingRowFocus = null;
        return;
      }
      _resolveRowFocus();
    });
  }

  void _moveEventRow(_Section section, int delta, {bool heading = false}) {
    final sections = _sections;
    final pending = _pendingRowFocus;
    final row =
        sections.indexWhere((s) => s.id == (pending?.section ?? section.id));
    if (row < 0) return;
    final next = row + delta;
    if (next < 0) {
      _focusToolbar();
    } else if (next < sections.length) {
      if (heading && _groupedBySport) {
        _focusRowHeading(sections[next]);
      } else {
        // Preserve the column, clamping only for a shorter neighbouring row.
        // Never choose a more distant sport just because its card aligns better.
        final column = sections[row].games.indexWhere((g) => pending == null
            ? (_cardNodes[sections[row].cardKey(g)]?.hasFocus ?? false)
            : sections[row].cardKey(g) == pending.key);
        _focusRowCard(
            sections[next], column.clamp(0, sections[next].games.length - 1));
      }
    }
  }

  KeyEventResult _onHeadingKey(_Section section, KeyEvent event) {
    if (!_tvNavigation ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    _navigationRevision++;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _pendingRowFocus = null;
      _chipNode('refresh').requestFocus();
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      final target =
          _sections.where((s) => s.id == _pendingRowFocus?.section).firstOrNull;
      _focusRowCard(target ?? section, 0);
    } else if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveEventRow(
          section, event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1,
          heading: true);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  final Map<String, FocusNode> _chipNodes = {};
  final _tabFocusMode = ValueNotifier(FocusManager.instance.highlightMode);
  void _tabFocusModeChanged(FocusHighlightMode mode) =>
      _tabFocusMode.value = mode;
  final Map<String, FocusNode> _cardNodes = {};
  final Map<String, String> _lastCardInRow = {};
  final Map<String, GlobalKey> _rowKeys = {};

  /// Per-row controllers preserve horizontal browsing positions.
  final Map<String, SportsScrollController> _rowScrolls = {};
  bool _initialFocusDone = false;
  final _verticalScroll = SportsScrollController();
  static const _verticalHeadingHeight = 36.0;
  static const _sportHeadingHeight = 30.0;
  static const _sportHeadingGap = 4.0;
  double get _sportSectionGap => _compactCards ? 4 : 8;
  List<_Section>? _browseSnapshot;
  Object? _browseScope;
  bool _restoringBrowseFocus = false;

  // Preserve card order within a row while browsing. Sports themselves keep
  // their alphabetical order; layout compensation preserves the visible row.
  void _lockBrowse() {
    if (_browseSnapshot != null) return;
    final current = _sections;
    if (current.isNotEmpty) _browseSnapshot = current;
  }

  void _releaseBrowse() {
    _browseSnapshot = null;
    _sectionsKey = null;
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_tabFocusModeChanged);
    _channelActivity.addListener(_onChannelActivity);
    WidgetsBinding.instance.addObserver(this);
    _showResumeHint = LiveResumeHint.hideWhileMounted();
    // Windows: the hero plays through DesktopMiniPlayer, not PlaybackService.

    _storage = context.read<StorageService>();
    final epg = context.read<EpgService>();
    _matcher = SportsChannelMatcher.shared(epg);
    _guideService = epg;
    _guideChangeRevisionAtOpen = epg.changeRevision;
    _seenGuideUpdatedAt = _storage.getEpgLastUpdated();
    epg.addListener(_onGuideServiceChanged);
    _playlistService = context.read<PlaylistManager>();
    _playlistService!.addListener(_onPlaylistServiceChanged);
    _screenOpen.start();
    _picks = SportsChannelPicks.load(_storage);
    _picksSource = _storage.getSportsChannelPicks();
    _follows = SportsFollows.load(_storage);
    _leagues = _savedLeagues();
    _browseFavoritesFilter = _favoritesFilter;
    _updateFavoriteFeeds();
    SportsService.preferencesRevision.addListener(_onHouseholdSportsChanged);
    _eventLeagues = _eventFeedsForScope;
    // Events starts unfiltered; other browsing tabs retain their own selection.
    final remembered = _storage.getSportsBrowseSelection();
    _browseSport = remembered.isNotEmpty && remembered[0].isNotEmpty
        ? remembered[0]
        : null;
    _browseLeague = remembered.length > 1 && remembered[1].isNotEmpty
        ? remembered[1]
        : favoriteSportsLeague(_storage)?.id;
    final display = _readDisplayPrefs();
    _hideScores = display.hideScores;
    _hideMyTeamsScores = display.hideMyTeamsScores;
    _showOdds = display.showOdds;
    _onlineExtras = _storage.getSportsOnlineExtras();
    _cardSize = display.cardSize;
    _preferredPlaylistId = _storage.getSportsPreferredPlaylistId();
    _channelFilter = SportsChannelFilter.values.firstWhere(
        (v) => v.name == _storage.getSportsChannelFilter(),
        orElse: () => SportsChannelFilter.possible);
    _timeFilter = SportsTimeFilter.values.firstWhere(
        (v) => v.name == _storage.getSportsTimeFilter(),
        orElse: () => SportsTimeFilter.liveAndSoon);
    final memoryHit = _restoreRecentMatches();
    if (!memoryHit) _boardRestore = _restoreDiskBoard();
    // Keep near-start coverage visible while preserving confidence labels.
    unawaited(_load());
    _ensureInitialFocus();
    // Live scores tick while the screen is visible; SportsService's own
    // freshness window decides whether a tick actually hits the network.
    _pollTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_covered &&
          !_backgrounded &&
          !_sportsPanelOpen &&
          mounted &&
          _events) {
        unawaited(_load(silent: true));
      }
    });
  }

  @override
  void didHaveMemoryPressure() => _matchSession.discardHiddenResults();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasBackgrounded = _backgrounded;
    _backgrounded = state != AppLifecycleState.resumed;
    if (!wasBackgrounded && _backgrounded && _events) _pauseEventWork();
    if (mounted) {
      _viewActive.value = !_covered && !_backgrounded && !_sportsPanelOpen;
    }
    if (wasBackgrounded && !_backgrounded && mounted) {
      // Phone settings and a sync from another TV can change these while the
      // app is away, and no route pops on resume, so this is the only chance
      // to pick them up without a restart.
      _rereadDisplayPrefs();
      if (!_covered && _events) unawaited(_load(silent: true));
    }
  }

  // RouteAwareRegion owns the inherited dependency. Callback checks read the
  // route directly so opening a picker does not rebuild the whole Sports hub.
  ModalRoute<dynamic>? _route;

  @override
  void didPushNext() {
    _returnRefresh?.cancel();
    _covered = true;
    if (_events) _pauseEventWork();
    _viewActive.value = false;
  }

  /// Settings > Sports can change these while this screen is covered. The
  /// hub listens for nothing else, so it re-reads them on return instead of
  /// keeping the values it read at startup.
  ({bool hideScores, bool hideMyTeamsScores, bool showOdds, String cardSize})
      _readDisplayPrefs() => (
            hideScores: _storage.getSportsHideScores(),
            hideMyTeamsScores: _storage.getSportsHideMyTeamsScores(),
            showOdds: _storage.getSportsShowOdds(),
            cardSize: _storage.getSportsCardSize(),
          );

  void _rereadDisplayPrefs() {
    final display = _readDisplayPrefs();
    if (display.hideScores == _hideScores &&
        display.hideMyTeamsScores == _hideMyTeamsScores &&
        display.showOdds == _showOdds &&
        display.cardSize == _cardSize) {
      return;
    }
    setState(() {
      _hideScores = display.hideScores;
      _hideMyTeamsScores = display.hideMyTeamsScores;
      _showOdds = display.showOdds;
      _cardSize = display.cardSize;
    });
  }

  /// A household sync wrote new sports picks or sports settings. Re-read the
  /// same state [_editLeagues] reloads and rebuild the board without a restart.
  void _onHouseholdSportsChanged() {
    if (!mounted) return;
    final picksSource = _storage.getSportsChannelPicks();
    if (picksSource != _picksSource) {
      _picksSource = picksSource;
      _picks = SportsChannelPicks.load(_storage);
    }
    _follows = SportsFollows.load(_storage);
    _leagues = _savedLeagues();
    _updateFavoriteFeeds();
    final display = _readDisplayPrefs();
    final preferredPlaylistId = _storage.getSportsPreferredPlaylistId();
    final channelFilter = SportsChannelFilter.values.firstWhere(
        (v) => v.name == _storage.getSportsChannelFilter(),
        orElse: () => SportsChannelFilter.possible);
    final timeFilter = SportsTimeFilter.values.firstWhere(
        (v) => v.name == _storage.getSportsTimeFilter(),
        orElse: () => SportsTimeFilter.liveAndSoon);
    final onlineExtras = _storage.getSportsOnlineExtras();
    final preferredChanged = preferredPlaylistId != _preferredPlaylistId;
    setState(() {
      _hideScores = display.hideScores;
      _hideMyTeamsScores = display.hideMyTeamsScores;
      _showOdds = display.showOdds;
      _cardSize = display.cardSize;
      _channelFilter = channelFilter;
      _timeFilter = timeFilter;
      _onlineExtras = onlineExtras;
      _preferredPlaylistId = preferredPlaylistId;
      if (_leagueFilter != null &&
          !_displayLeagues.any((l) => l.id == _leagueFilter)) {
        _leagueFilter = null;
      }
      if (_sportFilter != null &&
          !_displayLeagues
              .any((l) => l.espnPath.startsWith('$_sportFilter/'))) {
        _sportFilter = null;
      }
    });
    _clearDiskIfKeyChanged();
    if (preferredChanged) {
      _indexedPlaylistRevision = -1;
      _releaseBrowse();
    }
    _setMatchSession(SportsMatchSession());
    _lastMatchSignature = null;
    _syncEventLeagueScope();
    unawaited(_rematch());
    if (_events && !_loading) unawaited(_load(silent: true));
  }

  @override
  void didPopNext() {
    _covered = false;
    _viewActive.value = !_backgrounded && !_sportsPanelOpen;
    _rereadDisplayPrefs();
    // Settings > Sports can hide the hub while this route is covered. The pop
    // is issued from inside the navigator's own callback, so it waits a frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _covered || !_storage.getHideSports()) return;
      Navigator.of(context).maybePop();
    });
    _returnRefresh?.cancel();
    // Let the surface/focus handoff finish before refreshing. Repeated Back /
    // expand actions cancel this small debounce rather than rebuilding scores
    // and queuing matching on every route pop. Normal 30s polling is unchanged.
    _returnRefresh = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || _covered || _backgrounded || !_events) return;
      final recent = _lastLoadStarted;
      if (_lastLoadCompleted != null &&
          recent != null &&
          _now.difference(recent) < const Duration(seconds: 5)) {
        return;
      }
      unawaited(_load(silent: true));
    });
  }

  @override
  void dispose() {
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint(
          'IPTV_SPORTS leave events=${_games.length} guide=${_guideGames.length} checked=${_checkedGames.length} matching=$_matching');
    }
    appRouteObserver.unsubscribe(this);
    _guideService?.removeListener(_onGuideServiceChanged);
    _playlistService?.removeListener(_onPlaylistServiceChanged);
    SportsService.preferencesRevision
        .removeListener(_onHouseholdSportsChanged);
    FocusManager.instance.removeHighlightModeListener(_tabFocusModeChanged);
    _tabFocusMode.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _previewSeq++; // Ignore queued selections after this screen closes.

    _showResumeHint();
    _pollTimer?.cancel();
    _returnRefresh?.cancel();
    _viewActive.dispose();
    _listingTimer?.cancel();
    _heroFocus.dispose();
    _scoreActivity.dispose();
    _channelActivity.dispose();
    _channelStage.dispose();
    _activityReason.dispose();
    _moreEventsActivity.dispose();
    _pullActivity.dispose();
    _extraKey = null;
    _standingsFocus.dispose();
    _scheduleFocus.dispose();
    _standingsSearchFocus.dispose();
    _verticalScroll.dispose();
    for (final n in _chipNodes.values) {
      n.dispose();
    }
    for (final n in _cardNodes.values) {
      n.dispose();
    }
    for (final c in _rowScrolls.values) {
      c.dispose();
    }
    super.dispose();
  }

  DateTime get _day {
    final n = _now;
    return sportsCalendarDay(n, _dayOffset);
  }

  List<SportsLeague> get _shownLeagues => _displayLeagues
      .where((league) =>
          (_sportFilter == null ||
              league.espnPath.split('/').first == _sportFilter) &&
          matchesSportsLeague(league, _leagueFilter))
      .toList();

  Future<void> _load({bool silent = false, bool forceRefresh = false}) async {
    if (!_events || _sportsPanelOpen) return;
    if (silent && _loading && !forceRefresh) return;
    final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    if (audit != null) debugPrint('IPTV_SPORTS scores=start');
    _lastLoadStarted = _now;
    _lastLoadCompleted = null;
    final token = ++_loadToken;
    // A background score poll is not a load. Taking the loading state would
    // relabel the status line and every pending card on each tick, and clearing
    // the errors would erase a failure the viewer is reading. A refresh (silent
    // plus forceRefresh) is the viewer's own action and keeps the full path.
    final background = silent && !forceRefresh;
    if (!_matching) {
      _activityReason.value = forceRefresh
          ? 'Refreshing sports'
          : silent || _games.isNotEmpty
              ? 'Auto · scores'
              : 'Loading sports';
    }
    // Another Sports route (including multiview) may have changed a saved pick.
    // Re-parse only when the stored decisions moved: replacing the object on
    // every poll made the session treat all picks as changed and re-encode
    // every event's matching identity for nothing.
    final picksSource = _storage.getSportsChannelPicks();
    if (picksSource != _picksSource) {
      _picksSource = picksSource;
      _picks = SportsChannelPicks.load(_storage);
    }
    _pullActivity.value = null;
    if (!silent) _channelActivity.value = null;
    final day = _day;
    final extraKey =
        '${day.toIso8601String()}:${_eventLeagues.map((l) => l.id).join(',')}';
    if (_extraKey != extraKey) {
      _extraKey = extraKey;
      _moreEventsActivity.value = false;
      _extrasTask =
          null; // In-flight work for another day will discard its result.
    }
    final service = widget.scores ?? SportsService.instance;
    final scoreError = service.errorForDay(_eventLeagues, day);
    // A poll has nothing to publish unless it clears a failure that is on
    // screen or reports a different feed error; its rows paint the board when
    // they arrive. Rebuilding the whole screen for an empty update was the rest
    // of what a quiet tick cost.
    if (!background || _channelError != null || scoreError != _scoreError) {
      setState(() {
        // A fresh check supersedes any previous channel failure, whichever load
        // started it; the pass's own outcome replaces this immediately. Keeping
        // the old failure across a poll was tried and reverted: after a resume
        // the status has to fall back to the new scan, and a queued pass that
        // starts right after a failure needs this clear to report its own
        // outcome - see docs/NOTES.md, "A poll is not a verdict".
        _channelError = null;
        if (!background) {
          _loading = true;
          _error = null;
          _nextGame = null;
          _nextGameLooked = false;
        }
        // Only a viewer-initiated load replaces the board with cached events; a
        // refresh and a poll both keep what is on screen until new rows arrive.
        if (!silent) {
          final cached = service.cachedGamesForDay(_eventLeagues, day);
          _scoreRows = cached;
          _games = _withExtras(cached, day);
        }
        _scoreError = scoreError;
      });
    }
    // Warm the existing channel/guide cache during score downloads, even on
    // a cold open. The same coalesced queue handles arriving score batches.
    unawaited(_rematch(token));
    _loadExtras(day);
    final List<SportsGame> games;
    try {
      games = await service.gamesForDayWhileActive(_eventLeagues, day,
          forceRefresh: forceRefresh,
          shouldContinue: () =>
              mounted &&
              token == _loadToken &&
              _events &&
              !_covered &&
              !_backgrounded &&
              !_sportsPanelOpen,
          onStatus: (status) {
            // Progress belongs to the cold-open and refresh states; a poll
            // reports into the same notifier the status line reads.
            if (mounted && token == _loadToken && !background) {
              _scoreActivity.value = status;
            }
          },
          onProgress: (games) {
            if (!mounted || token != _loadToken || games.isEmpty) return;
            if (audit != null) {
              debugPrint(
                  'IPTV_SPORTS scores=progress events=${games.length} ms=${audit.elapsedMilliseconds}');
            }
            setState(() {
              _scoreRows = games;
              _games = _withExtras(games, day);
            });
            _ensureInitialFocus();
            unawaited(_rematch(token, 'Auto · new events'));
          });
    } catch (_) {
      // Normal feed failures are handled by the service. A failed cache/read or
      // unexpected provider response must also release refresh, while retaining
      // any events and channel checks that have already arrived.
      if (!mounted || token != _loadToken) return;
      _scoreActivity.value = null;
      setState(() {
        _loading = false;
        _scoreError = 'Could not update events. Try refreshing again.';
        _error = _games.isEmpty ? _scoreError : null;
      });
      _ensureInitialFocus();
      return;
    }
    if (!mounted || token != _loadToken) return;
    if (audit != null) {
      debugPrint(
          'IPTV_SPORTS scores=done events=${games.length} ms=${audit.elapsedMilliseconds}');
    }
    _scoreActivity.value = null;
    final nextScoreError = service.errorForDay(_eventLeagues, day);
    // A poll that hands back the same game objects cannot have moved a score,
    // a clock or a status, so the merged board and every card on it stay as
    // they are. Rebuilding both was what a quiet tick still cost.
    if (background &&
        nextScoreError == _scoreError &&
        !_replacedGames(games, _scoreRows)) {
      _lastLoadCompleted = _now;
    } else {
      setState(() {
        _scoreError = nextScoreError;
        _scoreRows = games;
        _games = _withExtras(games, day);
        _loading = false;
        _lastLoadCompleted = _now;
        _error = _games.isEmpty ? _scoreError : null;
        final heroKey = _heroGame == null ? null : _gameKey(_heroGame!);
        _heroGame = _games.where((g) => _gameKey(g) == heroKey).firstOrNull;
      });
    }
    _ensureInitialFocus();
    // Saved choices, channel names and broadcasters are available first;
    // the more expensive guide lookup can then enrich those results.
    unawaited(_rematch(token));
    _loadExtras(day);
    final filtered = sportsLeagueById(_leagueFilter ?? '');
    if (filtered != null &&
        service.errorForDay([filtered], day) == null &&
        !games.any((g) => g.league.id == filtered.id)) {
      final next = await service.nextGameStart(filtered, day);
      if (!mounted || token != _loadToken) return;
      setState(() {
        _nextGame = next;
        _nextGameLooked = true;
      });
    }
  }

  Future<void>? _refreshTask;
  Future<void> _refreshScores() {
    if (_loading && _refreshTask == null) return Future.value();
    return _refreshTask ??= _performRefresh().whenComplete(() {
      _refreshTask = null;
      if (mounted) setState(() {});
    });
  }

  Future<void> _performRefresh() async {
    _lastMatchSignature = null;
    final task = _load(silent: true, forceRefresh: true);
    final token = _loadToken;
    await task;
    if (!mounted || token != _loadToken) return;
    final error = _scoreError;
    if (error != null) {
      showSportsFeedNotice(context, onDetails: _showFeedDetails);
    }
  }

  // Scoreboard request tokens change every poll. Matching belongs to the
  // selected day/league scope, and must be allowed to finish across those polls.
  String get _matchScope =>
      '${_day.toIso8601String()}:${_eventLeagues.map((l) => l.id).join(',')}';
  bool _currentMatchScope(String scope) =>
      mounted && _events && !_sportsPanelOpen && scope == _matchScope;

  Object _matchingSignature(String scope) {
    final guide = context.read<EpgService>();
    final playlist = context.read<PlaylistManager>();
    return (
      scope,
      // No wall-clock bucket: the session ages each event on its own evidence,
      // so a pass runs only when something actually needs rechecking.
      playlist.liveRevision,
      guide.changeRevision,
      guide.currentGuideRevision,
      // The encoded identities as a revision int, not the map itself: the old
      // signature compared equal only because updateInputs kept one Map instance
      // for equal content, which any future refactor could have broken quietly.
      _matchSession.identitiesRevision
    );
  }

  /// How long the first pass waits for the all-channel guide preload. That
  /// preload reads now/next for every channel from every provider, so on a
  /// slow box it can hold the hub for a minute with every card saying
  /// "Waiting for channel check". Past this bound the pass starts and matches
  /// its own store slice instead; a preload that finishes later publishes one
  /// revision, which queues exactly one more pass.
  static const _preloadWait = Duration(seconds: 3);

  /// The catalogue restore, and the guide cache or a bounded wait for it,
  /// whichever finishes last. Waiting for the preload in full used to keep the
  /// first pass from matching an empty guide, at the cost of that whole read.
  Future<void> _startupReady() async {
    final playlist = context.read<PlaylistManager>();
    final epg = context.read<EpgService>();
    await playlist.whenRestored;
    await epg.initialCacheReady.timeout(_preloadWait, onTimeout: () {});
  }

  Future<void> _rematch([int? token, String reason = 'Auto · coverage']) async {
    if (!_events ||
        _sportsPanelOpen ||
        (token != null && token != _loadToken)) {
      return;
    }
    await _startupReady();
    final boardRestore = _boardRestore;
    if (boardRestore != null) await boardRestore;
    // The wait can outlive the screen or its scope; nothing may run after it.
    if (!mounted || !_events || _sportsPanelOpen) return;
    final scope = _matchScope;
    _syncMatchInputs();
    final sharedApplied =
        _applySharedBoardMapping(context.read<PlaylistManager>());
    if (sharedApplied) setState(() {});
    return _matchWork.request(() async {
      if (!_currentMatchScope(scope)) return;
      final signature = _matchingSignature(scope);
      if (sharedApplied) _lastMatchSignature = signature;
      if (signature == _lastMatchSignature &&
          _checkedGames.length == _games.length) {
        _targetedGuideRecheck = false;
        return;
      }
      // Known answers past their horizon are refreshed without touching the
      // board: same inputs, every event already has a result. Only new evidence
      // or a new event is worth a spinner and a status label. The same applies
      // to a disk restore when guide init only advances its runtime revision.
      final restoredSilent = _restoredRecheckPending &&
          _restoredPlaylistRevision == context.read<PlaylistManager>().liveRevision &&
          _sameInstant(
              _storage.getEpgLastUpdated(), _restoredDiscoveryGuideUpdatedAt);
      final allCompleted =
          !_games.any((g) => !_matchSession.wasCompleted(_gameKey(g)));
      final targetedSilent = _targetedGuideRecheck && allCompleted;
      final dueOnly = targetedSilent ||
          ((signature == _lastMatchSignature || restoredSilent) &&
              _matchSession.hasDueRechecks &&
              allCompleted);
      try {
        if (!_loading && !_matching && !dueOnly) {
          _activityReason.value = reason;
        }
        final completedSignature =
            await _matchVisibleGames(scope, silent: dueOnly);
        // Record completed work even if a score poll queued a follow-up. The
        // follow-up compares actual evidence inputs and usually becomes a no-op.
        if (completedSignature != null) {
          _saveCompletedBoard(scope, completedSignature);
          _targetedGuideRecheck = false;
        }
      } catch (_) {
        if (!_currentMatchScope(scope)) return;
        setState(() {
          _matching = false;
          _channelActivity.value = null;
          _channelError =
              'Channel check interrupted. Existing matches retained.';
        });
      }
    });
  }

  bool _publishGuideDiscovery(List<SportsGame> discovered,
      {required String scope,
      required int revision,
      required Object guideVersion,
      Map<String, List<ChannelMatch>> matches = const {},
      bool complete = true,
      DateTime? validUntil}) {
    if (!_currentMatchScope(scope)) return false;
    final playlist = context.read<PlaylistManager>();
    final versionChanged = _guideVersion != guideVersion;
    // EpgService.init publishes its first revision after the startup preload.
    // A discovery that started before it can complete with the previous
    // runtime revision while the persisted guide has not changed. Accept that
    // completion instead of discarding the whole guide scan. A real refresh
    // changes the stored timestamp and is handled by _onGuideServiceChanged.
    final startedBeforeInit =
        guideVersion is (int, int) && guideVersion.$1 == 0 &&
            _guideChangeRevisionAtOpen == 0 &&
            _guideVersion is (int, int) && (_guideVersion as (int, int)).$1 > 0 &&
            _sameInstant(_storage.getEpgLastUpdated(), _seenGuideUpdatedAt);
    if (playlist.liveRevision != revision ||
        (versionChanged && !(complete && startedBeforeInit))) {
      unawaited(_rematch());
      return false;
    }
    final completed = complete ? (revision, _guideVersion) : null;
    if (!complete || completed != _completedGuideDiscovery) {
      _guideDiscoveryUntil = null;
    }
    _completedGuideDiscovery = completed;
    _completedDiscoveryRevision = complete ? revision : null;
    if (complete) {
      _discoveryRestoredFromDisk = false;
      _restoredDiscoveryGuideUpdatedAt = null;
    }
    if (complete && validUntil != null) _guideDiscoveryUntil = validUntil;
    // A refresh may discover existing cards in a different order. Retain
    // still-current coverage until the complete scan can confirm removals.
    final coverage = complete || _guidePlaylistRevision != revision
        ? discovered
        : <String, SportsGame>{
            for (final game in _guideGames) game.id: game,
            for (final game in discovered) game.id: game,
          }.values.toList(growable: false);
    var changed = false;
    if (_guidePlaylistRevision != revision ||
        !sameGuideCoverage(coverage, _guideGames)) {
      _guideGames = coverage;
      _guidePlaylistRevision = revision;
      _games = _withGuideGames(_games, _day);
      if (_games.isNotEmpty) _error = null;
      changed = true;
    }
    if (matches.isNotEmpty) {
      // Discovery carries exact current/next programme bindings. Honour local
      // rejections and leave saved picks to the normal decision-aware pass.
      final accepted = <String, List<ChannelMatch>>{};
      for (final game in discovered) {
        final key = _gameKey(game);
        if (_picks.channelIdFor(game) != null || !matches.containsKey(key)) {
          continue;
        }
        final rejected = _picks.rejectedKeysFor(game);
        accepted[key] = matches[key]!
            .where((m) =>
                !sportsChannelRejected(rejected, m.channel.id, m.programme) &&
                (m.reason == MatchReason.pick ||
                    playlist.isSearchedInSports(m.channel.playlistId)))
            .toList();
      }
      changed = _matchSession.apply(
              accepted, _matchSession.identities, revision, _now,
              complete: false) ||
          changed;
    }
    if (changed) setState(() {});
    return true;
  }

  void _saveCompletedBoard(String scope, Object signature) {
    if (!_currentMatchScope(scope) || _matching) return;
    _lastMatchSignature = signature;
    _restoredRecheckPending = false;
    final diskKey = _diskBoardKey();
    _seenDiskKey = diskKey;
    SportsBrowseCache.shared.save(
        _browseCacheKey, _matchSession, _guideGames, signature, _now,
        games: _games,
        guideDiscovery: _guideDiscoveryMarker(),
        guideDiscoveryUntil: _guideDiscoveryUntil,
        guideVersion: _guideVersion,
        diskKey: diskKey);
    unawaited(_saveSharedBoardMap());
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint(
          'IPTV_SPORTS saved events=${_games.length} guide=${_guideGames.length} checked=${_checkedGames.length} version=$_guideVersion discovery=${_guideDiscoveryMarker() != null} until=${_guideDiscoveryUntil?.toIso8601String()}');
    }
  }

  void _scheduleGuideEnrichment(
      String scope, int revision, Object guideVersion) {
    Future<void>.delayed(Duration.zero, () {
      if (!mounted || !_currentMatchScope(scope)) return;
      unawaited(_enrichGuideInBackground(scope, revision, guideVersion));
    });
  }

  /// Let guide discovery finish after a channel-name board is already complete.
  /// It never blocks the first pass: new guide-only cards trigger one follow-up
  /// match, and a clean scan refreshes the saved discovery window.
  Future<void> _enrichGuideInBackground(
      String scope, int revision, Object guideVersion) async {
    if (!mounted || !_currentMatchScope(scope)) return;
    var completed = false;
    try {
      final discovered = await _matcher.discoverGuideEvents(
          onProgress: (update) {
        if (!mounted || !_currentMatchScope(scope)) return;
        final accepted = _publishGuideDiscovery(update.games,
            scope: scope,
            revision: revision,
            guideVersion:
                sportsGuideEvidenceVersion(update.evidenceVersion) ??
                    guideVersion,
            matches: update.matches,
            complete: update.complete,
            validUntil: update.validUntil);
        if (accepted && update.complete) completed = true;
      });
      if (!completed && mounted && _currentMatchScope(scope)) {
        // Cached or non-streaming discovery still updates coverage; without a
        // complete update it does not establish a discovery window.
        _publishGuideDiscovery(discovered,
            scope: scope,
            revision: revision,
            guideVersion: guideVersion,
            complete: false);
      }
    } catch (_) {
      return;
    }
    if (!mounted || !_currentMatchScope(scope)) return;
    _syncMatchInputs();
    final signature = _matchingSignature(scope);
    if (!_matching &&
        signature == _lastMatchSignature &&
        _games.isNotEmpty &&
        _games.every((g) => _checkedGames.contains(_gameKey(g)))) {
      _saveCompletedBoard(scope, signature);
      return;
    }
    unawaited(_rematch(null, 'Auto · guide'));
  }

  /// [silent] marks a refresh of results that only aged out. It runs the same
  /// matching work but publishes no progress, so nothing on screen changes
  /// (see [_pending]): no spinner, no "Channels: … events left", no card
  /// entering or leaving the Possible filter for work the viewer did not ask
  /// for and cannot see the result of until it lands.
  Future<Object?> _matchVisibleGames(String scope, {bool silent = false}) async {
    final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
        ? (Stopwatch()..start())
        : null;
    var lastAudit = -1000;
    if (audit != null) {
      debugPrint(
          'IPTV_SPORTS pass=${silent ? 'refresh' : 'start'} events=${_games.length}');
    }
    if (!_matching && !silent) setState(() => _matching = true);
    final playlist = context.read<PlaylistManager>();
    void status(SportsWorkProgress update) {
      if (silent) return;
      if (audit != null && audit.elapsedMilliseconds - lastAudit >= 1000) {
        lastAudit = audit.elapsedMilliseconds;
        debugPrint(
            'IPTV_SPORTS stage=${update.stage.name} completed=${update.completed} total=${update.total} ms=$lastAudit');
      }
      if (_currentMatchScope(scope)) _channelActivity.value = update;
    }

    // A restored or already completed guide discovery needs no new scan. The
    // background recheck only validates fixture matches; a changed guide or
    // an expired discovery window brings the scan back below.
    final discoveryAtPrepare = _dayOffset == 0 &&
        (_restoredDiscoveryStillCurrent() ||
            (_completedGuideDiscovery ==
                    (playlist.liveRevision, _guideVersion) &&
                _guideDiscoveryUntil != null &&
                _now.isBefore(_guideDiscoveryUntil!)));
    var preparedPlaylist = false;
    if (_indexedPlaylistRevision != playlist.liveRevision) {
      status(const SportsWorkProgress(SportsWorkStage.channels));
      await playlist.ensureLiveChannelsLoaded();
      if (!_currentMatchScope(scope)) return null;
      final revision = playlist.liveRevision;
      await _matcher.prepare(_matchChannels(playlist),
          onStatus: status,
          onGuideProgress: discoveryAtPrepare
              ? null
              : (update) {
                  if (!mounted) return;
                  _publishGuideDiscovery(update.games,
                      scope: scope,
                      revision: revision,
                      guideVersion: sportsGuideEvidenceVersion(
                              update.evidenceVersion) ??
                          _guideVersion,
                      matches: update.matches,
                      complete: update.complete,
                      validUntil: update.validUntil);
                });
      _supplement.configureTennisChannels(_matcher.skyTennisChannels);
      _indexedPlaylistRevision = revision;
      preparedPlaylist = true;
    }
    if (!_currentMatchScope(scope)) return null;
    if (preparedPlaylist) _loadExtras(_day);
    // Channel names often carry the matchup. Match them as soon as the
    // channel index is ready, before the guide snapshot, discovery scan or
    // title queries. Name, team-feed and pick rows are complete answers;
    // broadcaster/category hints stay provisional for the guide pass below.
    _syncMatchInputs();
    final earlyGames = _games
        .where((g) =>
            (_matches[_gameKey(g)]?.isEmpty ?? true) &&
            // A saved pick already answers this card; name matching can
            // neither improve it nor outrank it.
            !_answeredByPick(playlist, g) &&
            !g.isGuideEvent)
        .toList();
    if (earlyGames.isNotEmpty) {
      final revision = playlist.liveRevision;
      final identities = _matchSession.identities;
      final guideVersion = _guideVersion;
      bool guideFree(ChannelMatch match) =>
          match.isConfident &&
          (match.reason == MatchReason.name ||
              match.reason == MatchReason.teamFeed ||
              match.reason == MatchReason.pick);
      Map<String, List<ChannelMatch>> prepareEarly(
          Map<String, List<ChannelMatch>> rows,
          {required bool complete}) {
        final early = automaticSportsMatches(rows, playlist);
        return {
          for (final entry in early.entries)
            if (entry.value.isNotEmpty)
              entry.key: [
                for (final match in entry.value)
                  if ((complete && guideFree(match)) ||
                      match.reason == MatchReason.pick ||
                      !match.isConfident)
                    match
                  else
                    ChannelMatch(match.channel, MatchReason.league, 300,
                        detail: 'Broadcaster suggestion · checking guide',
                        programme: match.programme,
                        supportingBroadcasts: match.supportingBroadcasts)
              ]
        };
      }

      void publishNameMatches(Map<String, List<ChannelMatch>> rows,
          {required bool complete}) {
        if (!_currentMatchScope(scope) ||
            revision != playlist.liveRevision ||
            guideVersion != _guideVersion) {
          return;
        }
        final check = prepareEarly(rows, complete: complete);
        var changed = false;
        if (!complete) {
          changed = _matchSession.apply(check, identities, revision, _now,
              complete: false);
        } else {
          final ready = {
            for (final entry in check.entries)
              if (entry.value.any(guideFree)) entry.key: entry.value
          };
          if (ready.isNotEmpty) {
            changed = _matchSession.apply(ready, identities, revision, _now,
                    complete: true) ||
                changed;
          }
          final remaining = {
            for (final entry in check.entries)
              if (!ready.containsKey(entry.key)) entry.key: entry.value
          };
          if (remaining.isNotEmpty) {
            changed = _matchSession.apply(
                    remaining, identities, revision, _now,
                    complete: false) ||
                changed;
          }
        }
        if (changed) {
          setState(() {});
          if (audit != null) {
            debugPrint(
                'IPTV_SPORTS early_published events=${check.length} checked=${_checkedGames.length}/${_games.length} ms=${audit.elapsedMilliseconds}');
          }
        }
      }

      // Jump the startup warm-up: a name match needs no guide snapshot.
      final early = await _matcher.matchDay(earlyGames, _picks,
          interactive: true,
          includeGuide: false,
          includePossible: true,
          onProgress: (rows) => publishNameMatches(rows, complete: false));
      if (!_currentMatchScope(scope)) return null;
      publishNameMatches(early, complete: true);
    }
    _syncMatchInputs();
    if (_indexedPlaylistRevision != playlist.liveRevision) {
      unawaited(_rematch());
      return null;
    }
    if (_games.isNotEmpty &&
        _games.every((g) => _checkedGames.contains(_gameKey(g)))) {
      // Channel names (or user mappings) answer every fixture. Skip guide
      // setup and title queries now; discovery for today still runs in the
      // background so guide-only cards can join the board and be saved.
      final revision = playlist.liveRevision;
      final guideVersion = _guideVersion;
      if (_dayOffset == 0 &&
          (_guideDiscoveryMarker() != (revision, guideVersion) ||
              !_now.isBefore(_guideDiscoveryUntil ?? _now))) {
        _scheduleGuideEnrichment(scope, revision, guideVersion);
      }
      if (audit != null) {
        debugPrint('IPTV_SPORTS name_pass_done events=${_games.length} '
            'checked=${_checkedGames.length}/${_games.length} '
            'ms=${audit.elapsedMilliseconds}');
      }
      setState(() {
        _matching = false;
        _channelActivity.value = null;
        _channelError = null;
      });
      return _matchingSignature(scope);
    }

    await _matcher.primeGuide(onStatus: status);
    if (!_currentMatchScope(scope)) return null;
    if (_indexedPlaylistRevision != playlist.liveRevision) {
      unawaited(_rematch());
      return null;
    }
    // Cold discovery normally arrives during index preparation. If it could
    // not run (or evidence changed), retain the ordinary progressive fallback.
    final revision = playlist.liveRevision;
    final guideVersion = _guideVersion;
    var discoveryPending = _dayOffset == 0 &&
        (_guideDiscoveryMarker() != (revision, guideVersion) ||
            !_now.isBefore(_guideDiscoveryUntil ?? _now));
    bool publishDiscovery(List<SportsGame> discovered,
        {Map<String, List<ChannelMatch>> matches = const {},
        bool complete = true,
        DateTime? validUntil}) {
      final accepted = _publishGuideDiscovery(discovered,
          scope: scope,
          revision: revision,
          guideVersion: guideVersion,
          matches: matches,
          complete: complete,
          validUntil: validUntil);
      if (accepted && complete) discoveryPending = false;
      return accepted;
    }

    void publishGuideProgress(SportsGuideDiscovery update) {
      final evidence = sportsGuideEvidenceVersion(update.evidenceVersion);
      if (evidence != null && evidence != guideVersion) {
        return;
      }
      publishDiscovery(update.games,
          matches: update.matches,
          complete: update.complete,
          validUntil: update.validUntil);
    }

    Future<bool> discover() async =>
        publishDiscovery(await _matcher.discoverGuideEvents(
            onStatus: status, onProgress: publishGuideProgress));

    // Match only events whose evidence is due a check. Every event the viewer
    // can already press keeps its completed channels on screen untouched, and
    // an event with a saved pick is answered without any evidence at all - that
    // is the durable half of the answered set, and skipping it here is what
    // makes a reload stop re-matching a mapped board (Phase 2, batch plan).
    final plan = SportsMatchBatchPlan(alreadyComplete: _checkedGames);
    if (audit != null) {
      debugPrint('IPTV_SPORTS answered=${_checkedGames.length} '
          'events=${_games.length}');
    }
    Map<String, String>? contextFor;
    while (_currentMatchScope(scope)) {
      // A newer guide/catalogue must start a new pass. No partially stale batch
      // can acquire a completed signature or overwrite newer channel evidence.
      if (playlist.liveRevision != revision || _guideVersion != guideVersion) {
        unawaited(_rematch());
        return null;
      }
      _syncMatchInputs();
      final identities = _matchSession.identities;
      final currentGames = _games;
      if (!identical(contextFor, identities)) {
        final changed = await _matcher.rememberMatchContext(currentGames);
        if (changed) plan.invalidateTennis();
        contextFor = identities;
        // Scores/enrichment may have arrived while the worker learned context.
        // Select the next batch from the latest immutable input map.
        continue;
      }
      final batch = plan.next(currentGames, identities, _now);
      // A guide revision used to force a whole-day discovery scan even on a
      // board where every card already names its channel. Discovery binds
      // programmes for unanswered cards, so with none left it changes nothing
      // on screen and the scan is the only cost (Phase 2, discovery gate).
      if (discoveryPending &&
          !_boardAnswered() &&
          !batch.any((g) => SportsChannelMatcher.isReadyToWatch(g, _now))) {
        if (!await discover()) return null;
        continue;
      }
      if (batch.isEmpty) {
        setState(() {
          _matching = false;
          _channelActivity.value = null;
          _channelError = null;
        });
        // Capture the inputs actually completed, before another queued update
        // can run. A partial, failed or obsolete pass returns no signature.
        return _matchingSignature(scope);
      }
      final guideKeys =
          batch.where((g) => g.isGuideEvent).map(_gameKey).toSet();
      void apply(Map<String, List<ChannelMatch>> rows,
          {bool complete = false}) {
        var matches = automaticSportsMatches(rows, playlist);
        if (!_currentMatchScope(scope) ||
            playlist.liveRevision != revision ||
            _guideVersion != guideVersion) {
          return;
        }
        // Discovery has already bound these cards to their actual programme.
        // A provisional fixture preview must not hide that exact coverage.
        // The final batch still applies its ordinary conflict resolution.
        if (!complete && guideKeys.isNotEmpty) {
          matches = {
            for (final entry in matches.entries)
              if (!guideKeys.contains(entry.key)) entry.key: entry.value
          };
        }
        // New live competitors must be checked before promoting old confident
        // assignments. Empty/possible results and manual picks are already safe
        // to retain as completed, so progress does not fall back to zero.
        var provisionalChanged = false;
        if (!identical(identities, _matchSession.identities) &&
            batch.any((g) => g.state == GameState.live)) {
          provisionalChanged = _matchSession.apply({
            for (final entry in matches.entries)
              if (!guideKeys.contains(entry.key))
                entry.key: [
                  for (final match in entry.value)
                    if (!match.isConfident || match.reason == MatchReason.pick)
                      match
                    else
                      ChannelMatch(match.channel, MatchReason.league,
                          math.min(match.score, 300),
                          detail: 'Checking other live fixtures',
                          programme: match.programme,
                          supportingBroadcasts: match.supportingBroadcasts)
                ]
          }, identities, revision, _now, complete: false);
          matches = {
            for (final entry in matches.entries)
              if (entry.value
                  .every((m) => !m.isConfident || m.reason == MatchReason.pick))
                entry.key: entry.value
          };
        }
        final changed = _matchSession.apply(matches, identities, revision, _now,
                complete: complete) ||
            provisionalChanged;
        if (changed || complete) {
          final now = _now;
          if (complete ||
              _lastProgressSnapshot == null ||
              now.difference(_lastProgressSnapshot!) >=
                  const Duration(seconds: 1)) {
            SportsBrowseCache.shared.save(
                _browseCacheKey, _matchSession, _guideGames, null, now,
                games: _games,
                guideDiscovery: _guideDiscoveryMarker(),
                guideDiscoveryUntil: _guideDiscoveryUntil,
                guideVersion: _guideVersion);
            _lastProgressSnapshot = now;
          }
          setState(() {});
        }
      }

      final batchKeys = batch.map(_gameKey).toSet();
      final otherChecked =
          _checkedGames.where((key) => !batchKeys.contains(key)).length;
      late final Map<String, List<ChannelMatch>> matches;
      try {
        matches = await _matcher.matchDay(batch, _picks,
            includePossible: true,
            onGuideProgress: discoveryPending ? publishGuideProgress : null,
            onProgress: apply, onStatus: (update) {
          status(update.stage == SportsWorkStage.matching
              ? SportsWorkProgress(update.stage,
                  completed: (otherChecked + update.completed)
                      .clamp(0, currentGames.length),
                  total: currentGames.length,
                  detail: update.detail,
                  failed: update.failed)
              : update);
        });
      } catch (error, stack) {
        // A failed title query must not hide guide-only coverage that can be
        // recovered from the current snapshot without another title query.
        if (_currentMatchScope(scope) &&
            (discoveryPending || _guideGames.isNotEmpty)) {
          try {
            if (!discoveryPending || await discover()) {
              _syncMatchInputs();
              final expected = _matchSession.identities;
              final guideOnly = _games.where((g) => g.isGuideEvent).toList();
              final fallback = await _matcher.matchDay(guideOnly, _picks,
                  includePossible: true);
              if (_currentMatchScope(scope) &&
                  playlist.liveRevision == revision &&
                  _guideVersion == guideVersion &&
                  _matchSession.apply(
                      automaticSportsMatches(fallback, playlist), expected,
                      revision, _now,
                      complete: true)) {
                SportsBrowseCache.shared.save(
                    _browseCacheKey, _matchSession, _guideGames, null, _now,
                    games: _games,
                    guideDiscovery: _guideDiscoveryMarker(),
                                    guideDiscoveryUntil: _guideDiscoveryUntil,
                guideVersion: _guideVersion);
                unawaited(_saveSharedBoardMap());
                setState(() {});
              }
            }
          } catch (_) {
            // Preserve the original failure; the next refresh can retry.
          }
        }
        Error.throwWithStackTrace(error, stack);
      }
      if (!_currentMatchScope(scope)) return null;
      if (playlist.liveRevision != revision || _guideVersion != guideVersion) {
        unawaited(_rematch());
        return null;
      }
      // A pass that could not read the guide store matched on names alone.
      // Recording it as complete would leave every remaining card saying
      // "checked, no channel" until the next poll: a verdict this pass never
      // earned. Leave the events unchecked so the next trigger retries, and
      // keep a flipped guide revision able to end the slice read's cooldown.
      if (_matcher.guideSliceDeferred &&
          matches.values.every((rows) => rows.isEmpty)) {
        setState(() {
          _matching = false;
          _channelActivity.value = null;
          _channelError = null;
        });
        return null;
      }
      apply(matches, complete: true);
      plan.complete(batch, identities);
      if (audit != null) {
        debugPrint('IPTV_SPORTS batch=done events=${batch.length} '
            'checked=${_checkedGames.length}/${_games.length} ms=${audit.elapsedMilliseconds}');
      }
      // Retain the completed work, release worker ownership and reconsider live
      // arrivals before another bounded part of the later schedule.
      await Future<void>.delayed(Duration.zero);
    }
    return null;
  }

  static String _gameKey(SportsGame g) => SportsChannelPicks.eventKey(g);

  bool get _groupedBySport => _sportFilter == null && _leagueFilter == null;
  bool get _verticalGames => _narrow && !_groupedBySport;
  String _sportOf(SportsGame game) => game.league.espnPath.split('/').first;

  // Picker counts cover all enabled leagues for this day, irrespective of
  // the sport or Live filter. With channel applies to both counts and cards.
  Iterable<SportsGame> get _countableGames => _games.where(_acceptsChannel);
  Iterable<SportsGame> get _visibleGames => _scopedGames();
  Iterable<SportsGame> _scopedGames({bool favorites = true}) {
    final now = _now;
    final selected = _countableGames.where((g) =>
        (_sportFilter == null || _sportOf(g) == _sportFilter) &&
        matchesSportsLeague(g.league, _leagueFilter) &&
        (!favorites || !_onlyFavorites || _isFavoriteGame(g)) &&
        _timeFilter.accepts(g, now));
    // A conference and its poll view are one scoreboard: an event selected
    // through both would otherwise get a card under each league.
    return dedupeSportsEvents(selected);
  }

  void _setTimeFilter(SportsTimeFilter choice) {
    if (_timeFilter == choice) return;
    setState(() {
      _timeFilter = choice;
      _heroGame = null;
    });
    unawaited(_storage.setSportsTimeFilter(choice.name));
    if (choice != SportsTimeFilter.all && _dayOffset != 0) _setDay(0);
  }

  void _saveEventsSelection() {
    unawaited(_storage.setSportsEventsSelection(
        _sportFilter, _leagueFilter, _favoritesFilter.name));
  }

  void _selectSport(String? sport) {
    _rememberBrowseContext(sport, null);
    setState(() {
      _sportFilter = sport;
      _leagueFilter = null;
      _heroGame = null;
    });
    _saveEventsSelection();
    _syncEventLeagueScope();
    // Favorite league scores are already loaded: changing sport stays local.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusZone(0, _sections);
    });
  }

  Future<void> _setChannelFilter(SportsChannelFilter selected) async {
    if (_channelFilter == selected) return;
    setState(() {
      _channelFilter = selected;
      if (_heroGame != null && !_acceptsChannel(_heroGame!)) _heroGame = null;
    });
    await _storage.setSportsChannelFilter(selected.name);
    await _storage.setSportsWithChannel(_withChannel);
  }

  Object? _orderedSectionsKey;
  List<_Section> _orderedSections = const [];
  Object? _sectionsKey;
  List<_Section> _cachedSections = const [];
  List<_Section> get _sections {
    final scope = (
      _favoritesFilter,
      _sportFilter,
      _leagueFilter,
      _timeFilter,
      _channelFilter,
      _day,
      _leagues.map((l) => l.id).join('|')
    );
    if (_browseScope != scope) {
      if (_browseScope != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _browseScope == scope && _verticalScroll.hasClients) {
            _verticalScroll.jumpTo(0);
          }
        });
      }
      _browseScope = scope;
      _releaseBrowse();
    }
    // Possible-channel cards are visible while checking. Completion can remove
    // an unmatched card even when its empty match list has not changed.
    final sourceKey = (
      _games,
      _matches,
      _channelFilter == SportsChannelFilter.possible ? _checkedGames : null,
      _channelFilter == SportsChannelFilter.possible
          ? _showPendingChannels
          : false,
      _sportFilter,
      _leagueFilter,
      _timeFilter,
      _channelFilter,
      _dayOffset,
      (_timeFilter.includesSoon || _hasF1)
          ? _now.millisecondsSinceEpoch ~/ 60000
          : null,
      _follows.revision,
    );
    if (_orderedSectionsKey != sourceKey) {
      _orderedSectionsKey = sourceKey;
      _orderedSections = _makeSections(includeAllFavorites: true);
    }
    final key = (_favoritesFilter, sourceKey);
    if (_sectionsKey != key) {
      _sectionsKey = key;
      // Favorites preserve the already ranked order; toggling never re-sorts
      // an unchanged feed. Keep only one base snapshot and one local subset.
      final latest = _onlyFavorites
          ? [
              for (final section in _orderedSections)
                if (section.games.where(_isFavoriteGame).toList()
                    case final games when games.isNotEmpty)
                  _Section(section.id, section.label, games),
            ]
          : _orderedSections;
      final snapshot = _browseSnapshot;
      if (snapshot == null) {
        _cachedSections = latest;
      } else {
        final previous = {for (final section in snapshot) section.id: section};
        final stable = <_Section>[];
        for (final fresh in latest) {
          final old = previous[fresh.id];
          if (old == null) {
            stable.add(fresh);
            continue;
          }
          final games = {for (final g in fresh.games) _gameKey(g): g};
          stable.add(_Section(fresh.id, fresh.label, [
            for (final g in old.games)
              if (games.remove(_gameKey(g)) case final current?) current,
            ...games.values,
          ]));
        }
        _preserveBrowsePositions(_cachedSections, stable);
        _browseSnapshot = stable;
        _cachedSections = stable;
      }
    }
    return _cachedSections;
  }

  void _preserveBrowsePositions(List<_Section> before, List<_Section> after) {
    bool sameOrder() {
      if (before.length != after.length) return false;
      for (var i = 0; i < before.length; i++) {
        if (before[i].id != after[i].id ||
            before[i].games.length != after[i].games.length) {
          return false;
        }
        for (var j = 0; j < before[i].games.length; j++) {
          if (_gameKey(before[i].games[j]) != _gameKey(after[i].games[j])) {
            return false;
          }
        }
      }
      return true;
    }

    if (sameOrder()) return;
    final cardHeight = _rowCardHeight + 6;
    final rowHeight = _horizontalSectionExtent;
    final focusedKey = _focusedCardKey;
    final hasCardFocus =
        focusedKey != null && (_cardNodes[focusedKey]?.hasFocus ?? false);
    final focusedHeading = before
        .where((s) => _chipNodes[s.id]?.hasFocus ?? false)
        .firstOrNull
        ?.id;
    double anchorDelta(Map<String, double> before, Map<String, double> after,
        double offset, double extent, String? preferred) {
      if (preferred != null &&
          before.containsKey(preferred) &&
          after.containsKey(preferred)) {
        return after[preferred]! - before[preferred]!;
      }
      return sportsAnchorDelta(before, after, offset, extent);
    }

    Map<String, double> positions(List<_Section> sections) {
      final out = <String, double>{};
      var top = _verticalGames ? 4.0 : 0.0;
      for (final section in sections) {
        if (_verticalGames) {
          top += _verticalHeadingHeight;
          for (final g in section.games) {
            out[_gameKey(g)] = top;
            top += cardHeight;
          }
        } else {
          out[section.id] = top;
          top += rowHeight;
        }
      }
      return out;
    }

    if (_verticalScroll.hasClients) {
      _verticalScroll.compensate(anchorDelta(
          positions(before),
          positions(after),
          _verticalScroll.offset,
          _verticalGames ? cardHeight : rowHeight,
          hasCardFocus
              ? (_verticalGames ? focusedKey : _focusedSectionId)
              : (_verticalGames ? null : focusedHeading)));
    }
    if (!_verticalGames) {
      final next = {for (final s in after) s.id: s};
      final width = _rowCardWidth + 12;
      for (final s in before) {
        final controller = _rowScrolls[s.id], updated = next[s.id];
        if (controller == null || !controller.hasClients || updated == null) {
          continue;
        }
        Map<String, double> columns(_Section row) => {
              for (final (i, g) in row.games.indexed) _gameKey(g): i * width,
            };
        controller.compensate(anchorDelta(columns(s), columns(updated),
            controller.offset, width, hasCardFocus ? focusedKey : null));
      }
    }
    final oldKeys = [for (final s in before) ...s.games.map(_gameKey)];
    final newKeys = {for (final s in after) ...s.games.map(_gameKey)};
    final focused =
        oldKeys.where((k) => _cardNodes[k]?.hasFocus ?? false).firstOrNull;
    final removedHeading = before
        .where((s) =>
            (_chipNodes[s.id]?.hasFocus ?? false) &&
            !after.any((n) => n.id == s.id))
        .firstOrNull;
    if (focused != null && newKeys.contains(focused)) {
      _zone = _firstRowZone +
          after.indexWhere((s) => s.games.any((g) => _gameKey(g) == focused));
      return;
    }
    if (focused == null && removedHeading == null) return;
    final index = focused == null ? 0 : oldKeys.indexOf(focused);
    final replacement =
        oldKeys.skip(index).where(newKeys.contains).firstOrNull ??
            oldKeys.take(index).where(newKeys.contains).lastOrNull ??
            newKeys.firstOrNull;
    final navigation = _navigationRevision, scope = _browseScope;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          navigation != _navigationRevision ||
          scope != _browseScope) {
        return;
      }
      _restoringBrowseFocus = true;
      final sections = _sections;
      final section = sections
          .where((s) => s.games.any((g) => _gameKey(g) == replacement))
          .firstOrNull;
      if (section != null) {
        _focusRowCard(section,
            section.games.indexWhere((g) => _gameKey(g) == replacement));
      } else {
        _focusZone(_filterZone, sections);
      }
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _restoringBrowseFocus = false);
    });
  }

  /// The My Teams row ignores the sport/league filter — your teams wherever
  /// they play — while the day, time and channel filters still apply.
  List<SportsGame> _myTeamsGames() {
    final now = _now;
    return dedupeSportsEvents(_countableGames.where(
        (g) => _timeFilter.accepts(g, now) && _follows.involves(g))).toList();
  }

  List<_Section> _makeSections({bool includeAllFavorites = false}) {
    final visible = _scopedGames(favorites: !includeAllFavorites).toList();
    List<SportsGame> followedFirst(Iterable<SportsGame> games) =>
        orderSportsGames(games, followed: _follows.involves);
    if (_groupedBySport) {
      final bySport = <String, List<SportsGame>>{};
      for (final game in visible) {
        (bySport[_sportOf(game)] ??= []).add(game);
      }
      final sports = bySport.keys.toList()
        ..sort((a, b) => sportLabel(a).compareTo(sportLabel(b)));
      final mine = _myTeamsGames();
      return [
        // Hidden on days none of the followed teams play, so the sport rows
        // never shift for an empty strip.
        if (mine.isNotEmpty)
          _Section('my-teams', tr('My Teams'), [
            ...followedFirst(mine.where((g) => g.isLive)),
            ...followedFirst(mine.where((g) => g.state == GameState.pre)),
            ...followedFirst(mine.where((g) => g.state == GameState.post)),
          ]),
        for (final sport in sports)
          _Section('sport:$sport', sportLabel(sport), [
            ...followedFirst(bySport[sport]!.where((g) => g.isLive)),
            ...followedFirst(
                bySport[sport]!.where((g) => g.state == GameState.pre)),
            ...followedFirst(
                bySport[sport]!.where((g) => g.state == GameState.post)),
          ])
      ];
    }
    final live = followedFirst(visible.where((g) => g.isLive));
    final pre = followedFirst(visible.where((g) => g.state == GameState.pre));
    final post = followedFirst(visible.where((g) => g.state == GameState.post));
    final laterLabel = switch (_dayOffset) {
      0 => tr('Later today'),
      1 => tr('Tomorrow'),
      _ when _dayOffset < 0 => tr('Not played'),
      _ => tr('Scheduled'),
    };
    return [
      if (live.isNotEmpty)
        _Section(
            'live',
            live.any((g) => g.isGuideEvent) ? 'Live & on air' : tr('Live now'),
            live),
      if (pre.isNotEmpty)
        _Section(
            'pre',
            pre.any((g) => isF1BuildUp(g, _now))
                ? 'Build-up & upcoming'
                : laterLabel,
            pre),
      if (post.isNotEmpty) _Section('post', tr('Final'), post),
    ];
  }

  // ---------------------------------------------------------------- focus

  FocusNode _chipNode(String id) =>
      _chipNodes[id] ??= FocusNode(debugLabel: 'sports-chip-$id');

  FocusNode _cardNode(String key) =>
      _cardNodes[key] ??= FocusNode(debugLabel: 'sports-card-$key');

  String get _leagueChipId => 'leagues-gear';
  String get _dayChipId => 'day';

  void _ensureInitialFocus() {
    if (!_events) return;
    if (_initialFocusDone) return;
    _initialFocusDone = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_events ||
          _sportsPanelOpen ||
          _route?.isCurrent == false) {
        return;
      }
      // Fill an empty route without resetting a choice made before this
      // callback runs, including while scores are still loading.
      final focused = FocusManager.instance.primaryFocus;
      var alreadyInside = false;
      if (focused is! FocusScopeNode && focused?.context?.mounted == true) {
        focused!.context!.visitAncestorElements((element) {
          alreadyInside = identical(element, context);
          return !alreadyInside;
        });
      }
      if (alreadyInside) return;
      _chipNode('view-events').requestFocus();
    });
  }

  void _focusVerticalCard(String key) {
    final node = _cardNode(key);
    void focus() {
      if (!mounted || !sportsFocusAttached(node)) return;
      node.requestFocus();
      Scrollable.ensureVisible(node.context!);
    }

    if (sportsFocusAttached(node)) {
      focus();
      return;
    }
    var offset = 4.0;
    for (final section in _sections) {
      offset += _verticalHeadingHeight;
      final index = section.games.indexWhere((g) => _gameKey(g) == key);
      if (index >= 0) {
        if (_verticalScroll.hasClients) {
          _verticalScroll.jumpTo(
              (offset + index * _verticalCardExtent)
                  .clamp(0.0, _verticalScroll.position.maxScrollExtent));
        }
        WidgetsBinding.instance.addPostFrameCallback((_) => focus());
        return;
      }
      offset += section.games.length * _verticalCardExtent;
    }
  }

  void _focusZone(int zone, List<_Section> sections) {
    if (zone == 0) {
      // requestFocus alone doesn't scroll the chip row to it.
      final node = _chipNode(_narrow ? 'view-events' : _leagueChipId);
      node.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = node.context;
        if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.5);
      });
    } else if (_narrow && zone == 1) {
      _chipNode(_leagueChipId).requestFocus();
    } else if (sections.isEmpty) {
      _chipNode(_error == null ? 'nextgame' : 'retry-scores').requestFocus();
    } else {
      final s = sections[zone - _firstRowZone];
      final remembered = _lastCardInRow[s.id];
      final key = s.games.any((g) => _gameKey(g) == remembered)
          ? remembered!
          : _gameKey(s.games.first);
      if (_verticalGames) {
        _focusVerticalCard(key);
      } else {
        if (_groupedBySport) {
          _focusRowHeading(s);
        } else {
          _focusRowCard(s, s.games.indexWhere((g) => _gameKey(g) == key));
        }
      }
    }
    _zone = zone;
  }

  static const _liveAllId = 'liveall';

  /// "See all" beside Live now: with 2+ live games.
  bool get _showLiveAll => _visibleGames.where((g) => g.isLive).length >= 2;

  bool get _onLiveAll => _chipNodes[_liveAllId]?.hasFocus ?? false;

  /// Up from one of Live now's first two cards reaches "See all" (it sits
  /// above them); Down from it goes back to the row.
  bool _liveAllStep(int delta, List<_Section> sections) {
    if (!_showLiveAll || sections.firstOrNull?.id != 'live') return false;
    if (_onLiveAll) {
      _focusZone(delta < 0 ? _firstRowZone - 1 : _firstRowZone, sections);
      return true;
    }
    if (delta > 0 || _zone != _firstRowZone) return false;
    final live = sections.first.games;
    final i =
        live.indexWhere((g) => _cardNodes[_gameKey(g)]?.hasFocus ?? false);
    if (i < 0 || i > 1) return false;
    _chipNode(_liveAllId).requestFocus();
    _ensureRowVisible('live');
    return true;
  }

  Future<void> _openLiveList() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SportsLiveListScreen(
        leagues: _shownLeagues,
        day: _day,
        follows: _follows,
        hideScores: _hideScores,
        hideMyTeamsScores: _hideMyTeamsScores,
        matchGames: (games) => _matchGames(games, includePossible: true),
        onWatch: (channel) => _play(channel),
        onMenu: (game, matches, watch) => _openGame(game, matches, watch),
        initialGames: _visibleGames.toList(),
        channelFilter: _channelFilter,
        scores: widget.scores,
        initialMatches: _matches,
      ),
    ));
  }

  void _moveZone(int delta) {
    _navigationRevision++;
    if (_tvNavigation) {
      if (delta < 0) {
        _focusToolbar();
      } else {
        _focusEvents();
      }
      return;
    }
    final refresh = _chipNode('refresh');
    if (refresh.hasFocus) {
      _focusZone(delta < 0 ? _filterZone : _firstRowZone, _sections);
      return;
    }
    final sections = _sections;
    if ((_zone == _filterZone && delta > 0) ||
        (_zone == _firstRowZone &&
            delta < 0 &&
            (!_groupedBySport ||
                (sections.isNotEmpty &&
                    _chipNode(sections.first.id).hasFocus)))) {
      refresh.requestFocus();
      return;
    }
    if (_groupedBySport && _zone >= _firstRowZone) {
      final sections = _sections;
      final index = _zone - _firstRowZone;
      if (index < sections.length) {
        final section = sections[index];
        final heading = _chipNode(section.id);
        if (delta > 0 && heading.hasFocus) {
          final key = _lastCardInRow[section.id];
          final game =
              section.games.where((g) => section.cardKey(g) == key).firstOrNull ??
                  section.games.first;
          _cardNode(section.cardKey(game)).requestFocus();
          return;
        }
        if (delta < 0 && !heading.hasFocus) {
          heading.requestFocus();
          if (heading.context != null) {
            Scrollable.ensureVisible(heading.context!);
          }
          return;
        }
      }
    }
    if (_verticalGames) {
      final cards = _sections.expand((s) => s.games).toList();
      final current =
          cards.indexWhere((g) => _cardNodes[_gameKey(g)]?.hasFocus ?? false);
      final next = current + delta;
      if (current >= 0 && next >= 0 && next < cards.length) {
        _focusVerticalCard(_gameKey(cards[next]));
        return;
      }
    }
    if (_liveAllStep(delta, sections)) return;
    final target = _zone + delta;
    final rows = sections.isEmpty && _nextGame != null ? 1 : sections.length;
    if (target < 0 || target >= _firstRowZone + rows) return;
    _focusZone(target, sections);
  }

  /// Touch controls on Android phones.
  bool get _touch =>
      defaultTargetPlatform == TargetPlatform.android &&
      !context.read<AppPreferences>().isTelevision;

  /// Portrait layout: vertical games and persistent bottom navigation.
  bool get _landscape => sportsLandscape(context);
  bool get _compactCards => _narrow || _landscape;

  /// Sports options card size, applied to the card and to the layout
  /// arithmetic that slides rows and lists to a focused card.
  double get _cardScale => switch (_cardSize) {
        'small' => 0.9,
        'large' => 1.15,
        _ => 1.0,
      };

  double get _rowCardWidth =>
      (_landscape
              ? _GameCard.landscapeWidth
              : _narrow
                  ? _GameCard.compactWidth
                  : _GameCard.width) *
          _cardScale;
  double get _rowCardHeight =>
      (_landscape
              ? _GameCard.landscapeHeight
              : _narrow
                  ? _GameCard.compactHeight
                  : _GameCard.height) *
          _cardScale;

  /// One compact card plus its gap in the vertical phone list.
  double get _verticalCardExtent => _GameCard.compactHeight * _cardScale + 6;
  bool get _narrow => MediaQuery.sizeOf(context).width < 600;

  void _ensureRowVisible(String sectionId) {
    if (_restoringBrowseFocus) return;
    // A tap focuses the card; scrolling the page then would yank it away.
    if (_touch || _narrow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          (_tvNavigation && _focusedSectionId != sectionId) ||
          (_pendingRowFocus != null &&
              _pendingRowFocus!.section != sectionId)) {
        return;
      }
      final ctx = _rowKeys[sectionId]?.currentContext;
      if (ctx != null) _revealItem(ctx);
    });
  }

  // -------------------------------------------------------------- actions

  /// Events shows the leagues chosen in the league list, narrowed by any
  /// sport heading the viewer opened.
  List<SportsLeague> get _eventFeedsForScope => _onlyFavorites
      ? _favoriteFeeds
      : {
          for (final league in _leagues)
            if ((_sportFilter == null ||
                    league.espnPath.startsWith('$_sportFilter/')) &&
                matchesSportsLeague(league, _leagueFilter))
              league.id: league,
          // The league of a followed club is fetched even when it is not shown,
          // so that club's games can appear. My Teams ignores the filters, so
          // these are not narrowed by them either.
          for (final league in _followedFeeds) league.id: league,
        }.values.toList();

  void _syncEventLeagueScope() {
    final next = _eventFeedsForScope;
    if (next.length == _eventLeagues.length &&
        next.indexed
            .every((entry) => entry.$2.id == _eventLeagues[entry.$1].id)) {
      return;
    }
    _eventLeagues = next;
    // A hidden tab must not briefly publish the previous league's games when
    // it reopens. The visible load restores the appropriate service cache.
    _games = const [];
    _error = null;
    _lastLoadCompleted = null;
    // Invalidate stale feed callbacks before changing scope, even on a hidden tab.
    _loadToken++;
    if (_events) unawaited(_load());
  }

  void _jumpToNextGame() {
    final next = _nextGame;
    if (next == null) return;
    final offset = sportsCalendarDayOffset(_now, next);
    _setDay(offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chipNode(_dayChipId).requestFocus();
    });
  }

  void _setDay(int offset) {
    if (_dayOffset == offset) return;
    setState(() {
      _dayOffset = offset;
      if (offset != 0) _timeFilter = SportsTimeFilter.all;
      _heroGame = null;
    });
    unawaited(_load());
  }

  Future<void> _toggleScores() async {
    setState(() => _hideScores = !_hideScores);
    await _storage.setSportsHideScores(_hideScores);
  }

  Future<void> _toggleMyTeamsScores() async {
    setState(() => _hideMyTeamsScores = !_hideMyTeamsScores);
    await _storage.setSportsHideMyTeamsScores(_hideMyTeamsScores);
  }

  bool _hideScoresFor(SportsGame? game) => sportsShouldHideScore(
        game,
        hideAll: _hideScores,
        hideMyTeams: _hideMyTeamsScores,
        involves: _follows.involves,
      );

  Future<void> _toggleOdds() async {
    setState(() => _showOdds = !_showOdds);
    await _storage.setSportsShowOdds(_showOdds);
  }

  /// Shown leagues from storage: base leagues plus bank leagues the user
  /// added (a bank id that was sent back is dropped).
  List<SportsLeague> _savedLeagues() => savedSportsLeagues(_storage);

  void _pauseEventWork() {
    // Invalidate completion as well as progress. A cancelled partial load must
    // never be recorded as complete and suppress missing feeds on return.
    _loadToken++;
    _loading = false;
    _matching = false;
    _listingTimer?.cancel();
  }

  Future<T?> _showSportsPanel<T>(WidgetBuilder builder,
      {bool besidePreview = false, bool fullWidth = false}) async {
    if (_sportsPanelOpen) return null;
    _sportsPanelOpen = true;
    _pendingRowFocus = null;
    _navigationRevision++;
    _pauseEventWork();
    _viewActive.value = false;
    try {
      return await showSportsPanel<T>(
          context: context,
          builder: builder,
          besidePreview: besidePreview,
          fullWidth: fullWidth,
          maxWidth: fullWidth ? 1000 : 600);
    } finally {
      _sportsPanelOpen = false;
      if (mounted) _viewActive.value = !_covered && !_backgrounded;
    }
  }

  void _rememberBrowseContext(String? sport, String? league) {
    if (_browseSport == sport && _browseLeague == league) return;
    _browseSport = sport;
    _browseLeague = league;
    unawaited(_storage.setSportsBrowseSelection(sport, league));
  }

  void _rememberBrowseLeague(SportsLeague league) {
    _rememberBrowseContext(league.espnPath.split('/').first, league.id);
  }

  void _rememberScheduleScope(String? sport, String? league) {
    _rememberBrowseContext(sport, league);
  }

  SportsLeague? get _initialStandingsLeague => resolveSportsBrowseLeague(
      sportsStandingsLeagues,
      leagueId: _browseLeague,
      sport: _browseSport ?? _sportFilter,
      fallbackId: _leagueFilter ??
          (widget.standings ?? SportsStandingsService.instance).lastLeagueId);

  Future<void> _showGameDetails(SportsGame game) async {
    await _showSportsPanel<void>(
        (_) => SportsDetailsPanel(
            league: game.league,
            game: game,
            hideScores: _hideScoresFor(game)),
        besidePreview: true);
    if (mounted && _events) _resumeEvents();
  }

  Future<void> _editLeagues() async {
    final changed = await _showSportsPanel<bool>(
        (_) => const SportsLeagueManagerScreen(embedded: true));
    if (!mounted) return;
    if (changed != true) {
      if (_events) _resumeEvents();
      return;
    }
    setState(() {
      _leagues = _savedLeagues();
      // The manager can add or remove followed teams; reload so the Favorites
      // filter and My Teams use them without a restart.
      _follows = SportsFollows.load(_storage);
      _updateFavoriteFeeds();
      _lastLoadCompleted = null;
      if (_onlyFavorites &&
          _leagueFilter != null &&
          !_favoriteFeeds.any((l) => l.id == _leagueFilter)) {
        _leagueFilter = null;
      }
      if (_onlyFavorites &&
          _sportFilter != null &&
          !_favoriteFeeds
              .any((l) => l.espnPath.startsWith('$_sportFilter/'))) {
        _sportFilter = null;
      }
    });
    _syncEventLeagueScope();
    if (_events && !_loading) unawaited(_load());
  }

  /// Channel matches for games outside the day being shown (My Teams).
  Future<Map<String, List<ChannelMatch>>> _matchGames(List<SportsGame> games,
      {bool includePossible = false}) async {
    final playlist = context.read<PlaylistManager>();
    await playlist.ensureLiveChannelsLoaded();
    await _matcher.prepare(_matchChannels(playlist));
    return automaticSportsMatches(
        await _matcher.matchDay(games, _picks,
            includePossible: includePossible),
        playlist);
  }

  /// OK on a card: straight to the stream when a channel is matched (your
  /// pick ranks first), otherwise the menu so one can be picked. Holding OK
  /// always opens the menu (other channels / pick / forget) — OK
  /// popping the menu even with a channel assigned was one press too many.
  /// [matches] = My Teams' own (its games aren't all on the shown day).
  Future<void> _activateGame(SportsGame game,
      [List<ChannelMatch>? matches]) async {
    // Playback stays usable even while fresh channel evidence is pending.
    if (_isPreviewing(game)) return _play(_previewChannel!, game: game);
    final chosenFeed = _chosenFeed(game);
    if (chosenFeed != null) return _setPreview(game, chosenFeed);
    final feeds = _mappedFeeds(game);
    if (feeds != null) return _askFeed(game, feeds);
    final best = preferredPlaybackChannel(
        matches ?? _rowsFor(game) ?? const [], _channelFilter);
    if (best == null) return _openGame(game, matches);
    await _setPreview(game, best.channel);
  }

  /// Asks which of the two mapped feeds to watch, then remembers the answer for
  /// the session so later opens go straight to it.
  Future<void> _askFeed(
      SportsGame game, ({Channel home, Channel away}) feeds) async {
    final chosen = await showSportsDialog<Channel>(
        context: context,
        builder: (_) => _FeedChoiceDialog(game: game, feeds: feeds));
    if (chosen == null || !mounted) return;
    setState(() => _feedChoices[_gameKey(game)] = chosen.id);
    await _setPreview(game, chosen);
  }

  /// A channel chosen from the game's menu plays in the hero (OK there =
  /// full screen).
  Future<void> _watch(Channel channel, SportsGame game) =>
      _setPreview(game, channel);

  /// The active channel shared with the Live TV preview.
  static Channel? _playingNow(PlaybackService playback) =>
      playback.currentChannel;

  // ------------------------------------------------------------- preview

  /// The game playing in the hero, refreshed from the latest scores, or null
  /// when nothing Sports started is still what [PlaybackService] plays.
  SportsGame? _livePreview(PlaybackService playback) {
    final game = _previewGame;
    final channel = _previewChannel;
    if (game == null || channel == null) return null;
    if (_playingNow(playback)?.id != channel.id) return null;
    final key = _gameKey(game);
    return _games.where((g) => _gameKey(g) == key).firstOrNull ?? game;
  }

  bool _isPreviewing(SportsGame game) =>
      _livePreview(context.read<PlaybackService>()) != null &&
      _gameKey(_previewGame!) == _gameKey(game);

  SportsGame? _focusedCardGame() {
    for (final g in _games) {
      if (_cardNodes[_gameKey(g)]?.hasFocus ?? false) return g;
    }
    return null;
  }

  /// Play/Pause on a game card: its channel plays in the hero; again on the
  /// same card stops it. No channel yet = the menu, to pick one.
  void _onPlayKey() {
    final game = _focusedCardGame();
    if (game == null) return;
    if (_isPreviewing(game)) {
      unawaited(_setPreview(null, null));
      return;
    }
    if (_mappedFeeds(game) != null) {
      unawaited(_activateGame(game));
      return;
    }
    final best = preferredPlaybackChannel(
        _rowsFor(game) ?? const [], _channelFilter);
    if (best == null) {
      unawaited(_openGame(game));
      return;
    }
    unawaited(_setPreview(game, best.channel));
  }

  /// Starts [channel] for [game] in the hero, or stops the hero's stream
  /// (null). [PlaybackService.play] closes whatever played before (a
  /// background channel too), so audio never overlaps — but only if two
  /// plays never run at once: overlapping calls can leave the first stream
  /// orphaned and still playing (same family as Multiview's audio-underneath
  /// bug). So presses run one at a time, and a press superseded while
  /// waiting is skipped. Each start also waits for the stream to open (max
  /// 10 s) before the next one: 1-connection accounts reject a new
  /// connection while the old one is still closing.
  /// [waitReady]: hold the chain until the stream is up, so a quick second
  /// Play/Pause can't start a stream over one still connecting. OK skips it:
  /// it goes full screen at once (waiting kept the Fire Stick showing the
  /// hero for seconds first).
  Future<void> _setPreview(SportsGame? game, Channel? channel,
      {bool waitReady = true}) {
    if (game != null && channel != null) {
      SportsChannelAttempts.shared.record(game, channel.id);
      // Keep this game's own ranking, so a feed that turns out dead can fall
      // through to the next recommended one instead of dead-ending on the
      // card. PlaybackService tries a configured backup first, then this.
      final rows = _rowsFor(game);
      SportsFeedQueue.shared.set(
          rows == null ? const <Channel>[] : [for (final row in rows) row.channel]);
    } else {
      SportsFeedQueue.shared.clear();
    }
    if (widget.onChooseChannel != null) {
      return channel == null
          ? Future.value()
          : widget.onChooseChannel!(channel);
    }
    final seq = ++_previewSeq;
    final stopId = _previewChannel?.id;
    final playback = context.read<PlaybackService>();
    setState(() {
      _previewGame = game;
      _previewChannel = channel;
    });
    return _previewChain = _previewChain.then((_) async {
      if (!mounted || seq != _previewSeq) return;

      try {
        if (channel == null) {
          // Only what the hero itself was playing.
          if (stopId != null && playback.currentChannel?.id == stopId) {
            await playback.stop();
          }
          return;
        }
        await playback.play(channel);
        if (!waitReady) return;
        await playback.initFuture
            ?.timeout(const Duration(seconds: 10), onTimeout: () {});
      } catch (_) {
        // play() reports its own errors; keep the chain alive.
      }
    });
  }

  /// [watch]: how a chosen channel plays — the hero by default; the live
  /// list passes its own (full screen, back to the list). It also turns
  /// "Play here" into "Play" full screen (no hero there).
  final _channelBrowseSession = SportsChannelBrowseSession();
  bool _gamePickerOpen = false;
  Future<void> _openGame(SportsGame game,
      [List<ChannelMatch>? gameMatches,
      Future<void> Function(Channel, SportsGame)? watch]) async {
    if (_gamePickerOpen || _route?.isCurrent == false) return;
    final play = watch ?? _watch;
    // RedZone offers every channel named for it, so holding its card is the
    // way to choose between the provider's copies.
    final matches = gameMatches ??
        (game.league.id == kNflRedZoneLeague.id
            ? _redZoneMatches()
            : _rowsFor(game) ?? const <ChannelMatch>[]);
    final online = gameMatches == null ? _pickerMatches(game) : null;
    Widget menu(BuildContext context) {
      final playingChannel =
          context.select<PlaybackService, Channel?>(_playingNow);
      return SwallowHeldActivate(
          child: SportsChannelPickerDialog(
        matcher: _matcher,
        browseSession: _channelBrowseSession,
        playlistNames: {
          for (final profile in context.read<PlaylistManager>().profiles)
            profile.id: profile.name
        },
        rejectedKeys: _picks.rejectedKeysFor(game),
        onDecision: (row, rejected) async {
          if (rejected) {
            await _picks.rejectForGame(game, row.channel, row.programme);
          } else {
            await _picks.restoreForGame(game, row.channel, row.programme);
          }
          if (mounted) unawaited(_rematch());
        },
        // A mapping is a standing answer for every game with that team, so the
        // only way a wrong one stays wrong is if nothing ever forgets it. The
        // channel is rejected for this fixture too, or matching immediately
        // proposes the feed that was just rejected.
        onForgetTeamFeed: (match) async {
          final team = _mappedTeamFor(game, match.channel);
          if (team == null) return null;
          final key = SportsChannelPicks.teamKey(game, team);
          await _picks.clearTeamFeeds({key});
          await _picks.rejectForGame(game, match.channel, match.programme);
          if (mounted) unawaited(_rematch());
          return key;
        },
        // The key names the league and team, so the undo can put the mapping
        // back from the picker's own copy — the team object itself is no
        // longer reachable once the mapping is gone.
        onRestoreTeamFeed: (match, key) async {
          await _picks.setTeamFeeds({key: match.channel.id});
          await _picks.restoreForGame(game, match.channel, match.programme);
          if (mounted) unawaited(_rematch());
        },
        game: game,
        matches: matches,
        onlineMatches: online,
        // Rows the card already knows (mapped feeds, a pick) are shown at once:
        // an answered fixture is never scored, so waiting for a pass that will
        // not run left its menu empty.
        matching: gameMatches == null && matches.isEmpty && _pending(game),
        hideScores: _hideScoresFor(game),
        hasPick: _picks.channelIdFor(game) != null,
        allowDetails: !game.isGuideEvent,
        selectedId: _picks.channelIdFor(game),
        playingId: playingChannel?.id,
        // Only retain a missing channel when Sports started it for this event.
        // Otherwise the picker labels playback only for the top suggestion,
        // never just because it appears among broad sport-related alternatives.
        playingChannel: _isPreviewing(game) ? playingChannel : null,
        tileMatch: _displayedMatch(
            game, _livePreview(context.read<PlaybackService>()), matches),
        playFullScreen: watch != null,
        allowMultiview:
            widget.onChooseChannel == null && canOpenMultiview(context),
      ));
    }

    final origin = FocusManager.instance.primaryFocus;
    final route =
        DialogRoute<SportsChannelChoice>(context: context, builder: menu);
    _gamePickerOpen = true;
    final SportsChannelChoice? result;
    try {
      result = await Navigator.of(context).push(route);
      // Wait for focus/overlay disposal, but don't hold this guard through the
      // subsequent connection: another event's menu must remain usable then.
      await route.completed;
    } finally {
      _gamePickerOpen = false;
    }
    if (!mounted) return;
    if (_tvNavigation) {
      final target = watch == null ? _cardNodes[_gameKey(game)] : origin;
      if (target != null &&
          sportsFocusAttached(target) &&
          target.canRequestFocus) {
        target.requestFocus();
      } else if (_route?.isCurrent ?? false) {
        _focusEvents();
      }
    }
    if (result == null) return;
    if (result.details) {
      await _showGameDetails(game);
      return;
    }
    if (result.reset) {
      _feedChoices.remove(_gameKey(game));
      if (game.league.id == kNflRedZoneLeague.id) {
        await _picks.setRedZone(null);
      } else {
        await _picks.clearFor(game);
      }
      await _rematch();
      return;
    }
    final channel = result.channel;
    if (channel == null) return;
    if (widget.onChooseChannel != null) {
      await widget.onChooseChannel!(channel);
      return;
    }
    if (result.multiview) {
      await openChannelInMultiview(context, channel);
      return;
    }
    if (game.league.id == kNflRedZoneLeague.id) {
      // RedZone is a channel, not a fixture: the choice is remembered as the
      // RedZone channel itself, so next Sunday's card already opens it.
      if (channel.id != _picks.redZoneChannelId) {
        await _picks.setRedZone(channel.id);
        if (mounted) setState(() {});
      }
      await play(channel, game);
      return;
    }
    if (!result.manual) {
      if (_isMappedFeed(game, channel)) {
        // Choosing one of the mapped feeds is a feed choice, not a pick: a pick
        // outranks team feeds and would freeze the in-play swap for this game.
        if (mounted) setState(() => _feedChoices[_gameKey(game)] = channel.id);
      } else if (channel.id != _picks.channelIdFor(game)) {
        _feedChoices.remove(_gameKey(game));
        await _picks.pickForGame(game, channel.id);
        unawaited(_rematch());
      }
      await play(channel, game);
      return;
    }
    await _saveManualChannel(game, channel, play);
  }

  Future<void> _saveManualChannel(SportsGame game, Channel channel,
      Future<void> Function(Channel, SportsGame) play) async {
    final scope = await showSportsDialog<_PickScope>(
      context: context,
      builder: (_) => _PickScopeDialog(game: game, channel: channel),
    );
    if (scope == null || !mounted) return;
    _feedChoices.remove(_gameKey(game));
    switch (scope) {
      case _PickScope.game:
        await _picks.pickForGame(game, channel.id);
      case _PickScope.first when game.league.kind != SportsKind.team:
        await _picks.pickForSeries(game, channel.id);
      case _PickScope.first:
        await _picks.pickForTeam(game, game.first, channel.id);
      case _PickScope.second:
        await _picks.pickForTeam(game, game.second, channel.id);
    }
    unawaited(_rematch());
    if (!mounted) return;
    await play(channel, game);
  }

  /// Fullscreen [channel]. With [game] (Android), it goes through the hero
  /// preview, so Back from the player shows it there (one stream, no
  /// reconnect — the hero's VideoPlayerPane stays under the player the same
  /// way the TV guide's preview box does).
  Future<void> _play(Channel channel, {SportsGame? game}) async {
    if (widget.onChooseChannel != null) return widget.onChooseChannel!(channel);
    if (_openingPlayer || _leaving || _covered) return;
    _openingPlayer = true;
    try {
      // Same split as SearchScreen._openChannel: Windows has its own player.
      // A game takes the hero's session full screen (no reconnect); Back
      // there hands it back to DesktopMiniPlayer, i.e. the hero again.

      final int selection;
      final playback = context.read<PlaybackService>();
      if (game != null &&
          _previewChannel?.id == channel.id &&
          playback.currentChannel?.id == channel.id &&
          playback.controller != null) {
        // Reusing the active preview needs no connection queue. In particular,
        // opening fullscreen while it connects must not wait up to ten seconds
        // for the preview's readiness wait before showing the player.
        selection = _previewSeq;
      } else if (game != null) {
        final ready = _setPreview(game, channel, waitReady: false);
        selection = _previewSeq;
        await ready;
      } else {
        // A standalone channel: the hero goes back to normal and a preview
        // still waiting in the chain is skipped.
        selection = ++_previewSeq;
        setState(() {
          _previewGame = null;
          _previewChannel = null;
        });
        await _previewChain;
        if (!mounted || !_canOpenPlayer(selection)) return;
        await context.read<PlaybackService>().play(channel);
      }
      if (!mounted || !_canOpenPlayer(selection)) return;
      await PlayerScreen.open(Navigator.of(context), channel, game: game);
    } finally {
      _openingPlayer = false;
    }
  }

  bool _openingPlayer = false;
  bool _canOpenPlayer(int selection) =>
      mounted &&
      !_leaving &&
      !_covered &&
      selection == _previewSeq &&
      (_route?.isCurrent ?? false);

  // ---------------------------------------------------------------- build

  /// Live games first, then the next kick-offs. Only what the Events list is
  /// already showing, so the column can never disagree with the rows below it.
  Widget? _buildAgenda() {
    final entries = <SportsAgendaEntry>[];
    final seen = <String>{};
    for (final section in _sections) {
      for (final game in section.games) {
        if (!seen.add(_gameKey(game))) continue;
        final match = _channelFilter
            .preferred(_matches[_gameKey(game)] ?? const <ChannelMatch>[]);
        entries.add(SportsAgendaEntry(game: game, channel: match?.channel));
      }
    }
    final next = entries
        .where((e) => e.live || e.game.state == GameState.pre)
        .toList()
      ..sort((a, b) => a.live == b.live
          ? a.game.start.compareTo(b.game.start)
          : (a.live ? -1 : 1));
    if (next.length < 2) return null;
    return SportsPreviewAgenda(
        now: _now, entries: next.take(5).toList(growable: false));
  }

  /// The chosen RedZone channel, otherwise the first channel named RedZone.
  Channel? _redZoneChannel() => redZoneChannelOf(
      context.read<PlaylistManager>().visibleLiveChannels,
      _picks.redZoneChannelId);

  /// Every RedZone channel the playlist carries, as picker rows: holding the
  /// card offers the provider's own list instead of an empty search.
  List<ChannelMatch> _redZoneMatches() {
    final chosen = _picks.redZoneChannelId;
    return [
      for (final channel in context
          .read<PlaylistManager>()
          .visibleLiveChannels
          .where((c) => redZoneChannelName.hasMatch(c.name)))
        ChannelMatch(channel, MatchReason.pick,
            channel.id == chosen ? 100 : 90,
            detail: 'RedZone'),
    ];
  }

  /// RedZone is a channel, not a fixture: one card, on Sundays, and only while
  /// the playlist carries a channel for it. Its own channel is the match, so
  /// tapping it opens the chosen (or first RedZone) channel like any other
  /// card, and holding it still offers every RedZone channel to pick from.
  SportsGame? _redZoneCard(DateTime day) {
    if (sportsCalendarDay(day).weekday != DateTime.sunday) return null;
    if (!_eventLeagues.any((l) => l.id == 'nfl')) return null;
    final channel = _redZoneChannel();
    if (channel == null) return null;
    return nflRedZoneGame(day,
        logoUrl: channel.logoUrl,
        today: sportsCalendarDayOffset(_now, day) == 0);
  }

  @override
  Widget build(BuildContext context) {
    final sections = _events ? _sections : const <_Section>[];
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    // Fullscreen ownership and transport status belong to the player widgets;
    // only a channel change affects the event list and its preview summary.
    context.select<PlaybackService, Channel?>(_playingNow);
    final playback = context.read<PlaybackService>();
    final preview = _livePreview(playback);
    final current = _playingNow(playback);
    final playing = current != null && Channel.isLiveId(current.rawId);
    // An unrelated current channel must not inherit the focused game's score.
    Widget buildPreview(Widget activity) => widget.onChooseChannel != null
        ? activity
        : ValueListenableBuilder<SportsGame?>(
            valueListenable: _heroFocus,
            builder: (context, focusedGame, _) {
              final hero = _replays || ((_standings || _schedule) && !playing)
                  ? null
                  : playing
                      ? preview
                      : focusedGame;
              return _Hero(
                key: _heroKey,
                activity: activity,
                agenda: _events ? _buildAgenda() : null,
                replays: _replays,
                standings: _standings || _schedule,
                game: hero,
                matches:
                    hero == null ? null : _heroMatches(hero, preview),
                matching: hero != null && _pending(hero),
                hideScores: _hideScoresFor(hero),
                chooseFeed: hero != null && _awaitingFeed(hero),
                showOdds: _showOdds,
                playing: playing,
                touch: _touch,
                narrow: _narrow,
                sidebar: _landscape,
                compact: (_standings || _schedule) && _narrow && keyboardOpen,
                onVideoTap: playing
                    ? () => _replays
                        ? _playReplay(current)
                        : _play(current, game: preview)
                    : hero != null
                        ? () => _activatePreview(hero)
                        : null,
              );
            },
          );
    final content = TvPreviewRemoteNavigation(
        enabled: widget.onChooseChannel == null &&
            context.read<AppPreferences>().isTelevision &&
            playing,
        onFullscreen: () {
          final channel = context.read<PlaybackService>().currentChannel;
          if (channel != null) {
            // The game travels with the channel: without it the player cannot
            // offer its two feeds, which is the only way to fix a wrong one
            // without coming back here.
            PlayerScreen.open(Navigator.of(context), channel, game: preview);
          }
        },
        child: PopScope(
          canPop: _leaving || (_events && _groupedBySport),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_standings || _schedule) {
              _setGuideView('events');
              _chipNode('view-events').requestFocus();
            } else if (_replays) {
              final panel = _replayPanelKey;
              if (panel.currentState?.backToOverview() ?? false) return;
              _setGuideView('events');
            } else if (!_groupedBySport) {
              _selectSport(null);
            }
          },
          child: SportsScreenFrame(
              child: withTvThemeIfNeeded(
            context,
            (context) => Stack(
              children: [
                const Positioned.fill(child: SettingsGradientBackground()),
                Scaffold(
                  backgroundColor: Colors.transparent,
                  appBar: widget.onChooseChannel == null
                      ? null
                      : AppBar(
                          toolbarHeight: 42,
                          title: Text(
                              widget.selectionTitle ??
                                  'Choose a sports channel',
                              style: const TextStyle(fontSize: 15))),
                  bottomNavigationBar: _narrow &&
                          widget.onChooseChannel == null &&
                          !((_standings || _schedule) && keyboardOpen)
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: IptvBottomBar(
                              selected: 'sports', onSelect: _leaveFor))
                      : null,
                  body: SafeArea(
                    child: CallbackShortcuts(
                      bindings: {
                        if (_tvNavigation)
                          const SingleActivator(LogicalKeyboardKey.contextMenu):
                              () {
                            if (_schedule) {
                              _scheduleFocus.requestFocus();
                            } else if (_standings) {
                              _standingsFocus.requestFocus();
                            } else if (_replays) {
                              _guidePanel?.focusRefresh();
                            } else {
                              _chipNode('refresh').requestFocus();
                            }
                          },
                        if (_events) ...{
                          const SingleActivator(LogicalKeyboardKey.arrowUp):
                              () => _moveZone(-1),
                          const SingleActivator(LogicalKeyboardKey.arrowDown):
                              () => _moveZone(1),
                          // Remotes send one combined key or separate ones.
                          const SingleActivator(
                              LogicalKeyboardKey.mediaPlayPause): _onPlayKey,
                          const SingleActivator(LogicalKeyboardKey.mediaPlay):
                              _onPlayKey,
                          const SingleActivator(LogicalKeyboardKey.mediaPause):
                              _onPlayKey,
                        },
                      },
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(_narrow ? 10 : 20,
                            _narrow ? 4 : 6, _narrow ? 10 : 20, 0),
                        child: _schedule
                            ? SportsSchedulePanel(
                                key: const ValueKey('sports-inline-schedule'),
                                browseState: _scheduleBrowse,
                                follows: _follows,
                                entryFocus: _scheduleFocus,
                                onFocusToolbar: _focusToolbar,
                                service: widget.scores,
                                initialLeague: _scheduleBrowse.leagueId == null
                                    ? null
                                    : sportsLeagueById(
                                        _scheduleBrowse.leagueId!),
                                overviewLeagues:
                                    _browseFavoritesFilter.isFiltered
                                        ? _favoriteScheduleFeeds
                                        : _allScheduleFeeds,
                                favoritesFilter: _browseFavoritesFilter,
                                keyboardOpen: keyboardOpen,
                                onLeagueChanged: _rememberBrowseLeague,
                                onScopeChanged: _rememberScheduleScope,
                                onManageLeagues: _editLeagues,
                                onFavoritesChanged: _setBrowseFavoritesFilter,
                                onGameDetails: _showGameDetails,
                                channelMatchForGame: (game) =>
                                    _displayedMatch(game, preview),
                                onWatchGame: (game, match) =>
                                    _activateGame(game, [match]),
                                hideScores: _hideScores,
                                hideMyTeamsScores: _hideMyTeamsScores,
                                showOdds: _showOdds,
                                clock: widget.clock,
                                layoutBuilder: (filters, actions, content) =>
                                    SportsHubLayout(
                                        header: _buildHeader(filters,
                                            actions: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  actions,
                                                  _buildSportsOptions()
                                                ])),
                                        preview: buildPreview(
                                            const SizedBox.shrink()),
                                        content: content))
                            : _standings
                                ? SportsTeamsScreen(
                                    key:
                                        const ValueKey('sports-inline-standings'),
                                    follows: _follows,
                                    service: widget.standings,
                                    initialLeague: _initialStandingsLeague,
                                    onLeagueChanged: _rememberBrowseLeague,
                                        favoritesFilter: _browseFavoritesFilter,
                                    onFavoritesChanged: _setBrowseFavoritesFilter,
                                    onManageLeagues: _editLeagues,
                                    embedded: true,
                                    keyboardOpen: keyboardOpen,
                                    browseState: _standingsBrowse,
                                    entryFocusNode: _standingsFocus,
                                    searchFocusNode: _standingsSearchFocus,
                                    onFocusToolbar: _focusToolbar,
                                    onTeamDetails: (league, row) => _showSportsPanel<void>((_) => SportsDetailsPanel(league: league, team: row.team, standing: row, hideScores: _hideScores), besidePreview: true),
                                    layoutBuilder: (filters, actions, content) => SportsHubLayout(header: _buildHeader(filters, actions: Row(mainAxisSize: MainAxisSize.min, children: [actions, _buildSportsOptions()])), preview: buildPreview(const SizedBox.shrink()), content: content))
                                : _replays
                                    ? ValueListenableBuilder<bool>(
                                        valueListenable: _viewActive,
                                        builder: (context, active, _) =>
                                            SportsReplaysPanel(
                                          key: _replayPanelKey,
                                          onFocusToolbar: _focusToolbar,
                                          active: active,
                                          playingId: current?.id,
                                          onPlay: _playReplay,
                                          layoutBuilder: (filters, activity,
                                                  actions, content) =>
                                              SportsHubLayout(
                                                  showPreview:
                                                      widget.onChooseChannel ==
                                                          null,
                                                  header: _buildHeader(filters,
                                                      actions: Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            actions,
                                                            _buildReplayInfo()
                                                          ])),
                                                  preview:
                                                      buildPreview(activity),
                                                  content: content),
                                        ),
                                      )
                                    : SportsHubLayout(
                                        showPreview: widget.onChooseChannel == null,
                                        header: _buildHeader(
                                            const SizedBox.shrink(),
                                            actions: Row(mainAxisSize: MainAxisSize.min, children: [
                                              SportsToolbarActions(children: [
                                                _buildLeaguesGear(),
                                                _buildEventFilterButton(),
                                                _buildDayPicker(),
                                                _buildSportsOptions(),
                                              ]),
                                            ])),
                                        preview: buildPreview(_buildLoadingStatus()),
                                        content: _buildBody(sections, preview)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          )),
        ));
    return RouteAwareRegion(
        listener: this,
        onRouteChanged: (route) => _route = route,
        child: content);
  }

  Future<void> _leaveFor(String destination) async {
    if (destination == 'sports' || _leaving) return;
    final canPopNow = _route?.popDisposition == RoutePopDisposition.pop;
    setState(() => _leaving = true);
    _previewSeq++;
    if (!mounted) return;
    if (canPopNow) {
      Navigator.of(context).pop(destination);
      return;
    }
    // A filtered/replay view first needs to update its PopScope permission.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(destination);
    });
  }

  void _setGuideView(String view) {
    if (_sportsView == view) return;
    if (view == 'schedule') {
      _scheduleBrowse.favoritesFilter = _browseFavoritesFilter;
      final league =
          _browseLeague == null ? null : sportsLeagueById(_browseLeague!);
      final scheduleLeague = league != null &&
              supportsSportsSchedule(league) &&
              league.id != 'rugby.live'
          ? league.id
          : null;
      if (!_scheduleBrowse.initialized) _scheduleBrowse.days = 1;
      if (_scheduleBrowse.sport != _browseSport ||
          _scheduleBrowse.leagueId != scheduleLeague) {
        _scheduleBrowse.sport = _browseSport;
        _scheduleBrowse.leagueId = scheduleLeague;
        _scheduleBrowse.offset = 0;
        _scheduleBrowse.selectedDay = null;
      }
      _scheduleBrowse.initialized = true;
    }
    _pullActivity.value = null;
    _channelActivity.value = null;
    _pendingRowFocus = null;
    _navigationRevision++;
    if (_events) {
      // In-flight feeds may finish into their shared cache, but hidden event
      // batches must not rebuild or steal focus from the standings pane.
      _pauseEventWork();
    }
    setState(() => _sportsView = view);
    _listingTimer?.cancel();
    if (_events) _resumeEvents();
  }

  void _resumeEvents() {
    // Present retained events before resuming cached feed preparation.
    unawaited(WidgetsBinding.instance.endOfFrame.then<void>((_) {
      if (!mounted || !_events || _sportsPanelOpen) return;
      final completed = _lastLoadCompleted;
      if (completed == null ||
          _scoreError != null ||
          _now.difference(completed) >= const Duration(seconds: 30) ||
          _now.isBefore(completed)) {
        unawaited(_load(silent: _games.isNotEmpty));
        return;
      }
      // A quick return is still inside the existing poll interval. Resume
      // channel work without regrouping every score feed.
      _loadExtras(_day);
      unawaited(_rematch());
    }));
  }

  Future<void> _playReplay(Channel channel) async {
    if (widget.onChooseChannel != null) return widget.onChooseChannel!(channel);
    final playing = _playingNow(context.read<PlaybackService>());
    if (playing?.id == channel.id) {
      await PlayerScreen.open(Navigator.of(context), channel);

      return;
    }
    await _setPreview(null, channel);
  }

  Widget _buildViewTabs() => ValueListenableBuilder<FocusHighlightMode>(
      valueListenable: _tabFocusMode,
      builder: (context, mode, _) {
        // Logical focus survives touch navigation. Only keyboard/remote input
        // should paint it; the selected page always retains its underline.
        final showFocus =
            _tvNavigation || mode == FocusHighlightMode.traditional;
        final tabs = <Widget>[
          for (final view in [
            'events',
            if (widget.onChooseChannel == null) ...['standings', 'schedule'],
            'replays'
          ])
            Padding(
                padding: const EdgeInsets.only(right: 3),
                child: Builder(
                    builder: (context) => TextButton(
                          key: ValueKey('sports-view-$view'),
                          focusNode: _chipNode('view-$view'),
                          onFocusChange: (focused) {
                            if (focused) {
                              _zone = 0;
                              _revealItem(context);
                            }
                          },
                          onPressed: () {
                            _chipNode('view-$view').requestFocus();
                            _setGuideView(view);
                            _revealItem(context);
                          },
                          style: ButtonStyle(
                            animationDuration: Duration.zero,
                            minimumSize: WidgetStatePropertyAll(Size(
                                0,
                                _tvNavigation
                                    ? 34
                                    : sportsTouchControlHeight(context))),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: WidgetStatePropertyAll(
                                EdgeInsets.symmetric(
                                    horizontal: _narrow ? 2 : 8)),
                            textStyle: const WidgetStatePropertyAll(TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w600)),
                            foregroundColor: WidgetStatePropertyAll(
                                _sportsView == view
                                    ? Theme.of(context).colorScheme.onSurface
                                    : Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                            backgroundColor: WidgetStateProperty.resolveWith(
                                (states) => showFocus &&
                                        states.contains(WidgetState.focused)
                                    ? Theme.of(context)
                                        .colorScheme
                                        .primary
                                        .withValues(alpha: .18)
                                    : Colors.transparent),
                            // Resolve side explicitly: the app theme's focus
                            // border otherwise overrides the shape's side.
                            side: WidgetStateProperty.resolveWith((states) =>
                                BorderSide(
                                    color: showFocus &&
                                            states.contains(WidgetState.focused)
                                        ? Theme.of(context).colorScheme.primary
                                        : Colors.transparent)),
                            shape: const WidgetStatePropertyAll(
                                RoundedRectangleBorder(
                                    borderRadius:
                                        BorderRadius.all(Radius.circular(6)))),
                          ),
                          child: Semantics(
                              selected: _sportsView == view,
                              child: Container(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 7),
                                decoration: BoxDecoration(
                                    border: Border(
                                        bottom: BorderSide(
                                            width: 2,
                                            color: _sportsView == view
                                                ? Theme.of(context)
                                                    .colorScheme
                                                    .primary
                                                : Colors.transparent))),
                                child: Text(switch (view) {
                                  'standings' => 'Standings',
                                  'schedule' => 'Schedule',
                                  'replays' => 'Replays',
                                  _ => 'Events'
                                }),
                              )),
                        ))),
        ];
        return FocusTraversalOrder(
            order: const NumericFocusOrder(0),
            child: _narrow
                ? LayoutBuilder(builder: (context, box) {
                    final scale =
                        MediaQuery.textScalerOf(context).scale(11.5) / 11.5;
                    final columns = box.maxWidth / tabs.length >= 57 * scale
                        ? tabs.length
                        : 3;
                    return Wrap(children: [
                      for (final tab in tabs)
                        SizedBox(width: box.maxWidth / columns, child: tab)
                    ]);
                  })
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: tabs)));
      });

  Widget _buildHeader(Widget filters, {required Widget actions}) =>
      SportsToolbarNavigation(
          key: _toolbarKey,
          enabled: _tvNavigation,
          onDown: (node) {
            _lastToolbarFocus = node;
            if (_schedule) {
              _scheduleFocus.requestFocus();
            } else if (_standings) {
              _standingsSearchFocus.requestFocus();
            } else if (_replays) {
              _guidePanel?.focusContent();
            } else {
              _focusEvents();
            }
          },
          child: LayoutBuilder(builder: (context, constraints) {
            final columns = _landscape && widget.onChooseChannel == null;
            return Padding(
              padding: EdgeInsets.only(
                  bottom: compactSportsControls(context) ? 2 : 4),
              child: Column(children: [
                if (_narrow)
                  _buildViewTabs()
                else
                  SizedBox(
                      height: sportsFilterHeight(context).clamp(
                          _tvNavigation
                              ? 0.0
                              : sportsTouchControlHeight(context),
                          double.infinity),
                      child: Row(children: [
                        SizedBox(
                            width: columns
                                ? sportsPreviewWidth(constraints.maxWidth)
                                : widget.onChooseChannel == null
                                    ? 280
                                    : 210,
                            child: _buildViewTabs()),
                        SizedBox(width: columns ? 12 : 8),
                        Expanded(
                            child: FocusTraversalOrder(
                                order: const NumericFocusOrder(1),
                                child: filters)),
                        const SizedBox(width: 6),
                        FocusTraversalOrder(
                            order: const NumericFocusOrder(2), child: actions),
                      ])),
                if (_narrow &&
                    !((_standings || _schedule) &&
                        MediaQuery.viewInsetsOf(context).bottom > 0)) ...[
                  SizedBox(height: compactSportsControls(context) ? 2 : 6),
                  SizedBox(
                      height: sportsFilterHeight(context).clamp(
                          _tvNavigation
                              ? 0.0
                              : (_schedule
                                  ? sportsScheduleControlHeight(context)
                                  : sportsTouchControlHeight(context)),
                          double.infinity),
                      child: FocusTraversalOrder(
                          order: const NumericFocusOrder(1),
                          child: Row(children: [
                            Expanded(child: filters),
                            if (!_splitEventActions) ...[
                              const SizedBox(width: 4),
                              actions,
                            ],
                          ]))),
                  if (_splitEventActions) ...[
                    const SizedBox(height: 4),
                    Align(alignment: Alignment.centerRight, child: actions),
                  ],
                ],
              ]),
            );
          }));

  Widget _buildReplayInfo() => SizedBox(
      width: 30,
      child: IconButton(
          tooltip: 'About replays',
          icon: const Icon(Icons.info_outline, size: 18),
          padding: EdgeInsets.zero,
          onPressed: () => showSportsDialog<void>(
              context: context,
              builder: (context) => SportsCompactDialog(
                    title: 'Replays on your channels',
                    actions: [
                      TextButton(
                          onPressed: () => popRouteIfCurrent(context),
                          child: const Text('Got it'))
                    ],
                    child: const Text(
                        'Sports programs airing now, using replay labels, past event dates and classic seasons in the guide. Likely replays have a clear event listing but no live marker; they are marked separately.\n\nTap to preview; tap again for fullscreen. Open the details button for the full program description and any other channels.\n\nNo scores are shown here. Use the ••• menu to hide likely replays or browse replay channels without current program details; their availability is unverified. Highlights, info channels and inactive slots are excluded. Refresh checks the saved guide; normal guide updates continue as usual.',
                        style: TextStyle(fontSize: 12, height: 1.4)),
                  ))));

  bool get _hasScoreIssues =>
      _scoreError != null || (_scoreActivity.value?.failed ?? 0) > 0;

  void _showFeedDetails() {
    final issues = (widget.scores ?? SportsService.instance)
        .issuesForDay(_eventLeagues, _day);
    showSportsDialog<void>(
        context: context,
        builder: (_) => SportsFeedDiagnostics(issues: issues));
  }

  Widget _buildScoreRefresh() => ValueListenableBuilder<SportsWorkProgress?>(
      valueListenable: _scoreActivity,
      builder: (context, _, __) {
        final showInfo = _hasScoreIssues;
        if (!showInfo && (_chipNodes['feed-info']?.hasFocus ?? false)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_hasScoreIssues && (_route?.isCurrent ?? false)) {
              _chipNode('refresh').requestFocus();
            }
          });
        }
        return Row(mainAxisSize: MainAxisSize.min, children: [
          if (showInfo)
            SizedBox(
                width: 28,
                height: 28,
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) {
                    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                      return KeyEventResult.ignored;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                      _chipNode('refresh').requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                      _focusToolbar();
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      _focusEvents();
                      return KeyEventResult.handled;
                    }
                    if (event is KeyDownEvent &&
                        (event.logicalKey == LogicalKeyboardKey.select ||
                            event.logicalKey ==
                                LogicalKeyboardKey.gameButtonA)) {
                      _showFeedDetails();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: IconButton(
                      key: const ValueKey('sports-feed-info'),
                      focusNode: _chipNode('feed-info'),
                      tooltip: 'Event feed error details',
                      constraints:
                          const BoxConstraints.tightFor(width: 28, height: 28),
                      padding: EdgeInsets.zero,
                      onPressed: _showFeedDetails,
                      color: interfaceColor(context, Colors.white60),
                      icon: const Icon(Icons.info_outline, size: 15)),
                )),
          _buildScoreRefreshButton(),
        ]);
      });

  Widget _buildScoreRefreshButton() => SizedBox(
      width: 30,
      height: 28,
      child: Focus(
          canRequestFocus: false,
          onKeyEvent: (_, event) {
            if (_tvNavigation &&
                (event is KeyDownEvent || event is KeyRepeatEvent)) {
              if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                _focusEvents();
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                if (_hasScoreIssues) _chipNode('feed-info').requestFocus();
                return KeyEventResult.handled;
              }
            }
            if (event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.select ||
                    event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
              if (!_loading && _refreshTask == null) _refreshScores();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: IconButton(
            key: const ValueKey('sports-refresh'),
            focusNode: _chipNode('refresh'),
            tooltip: 'Refresh scores and channels',
            constraints: const BoxConstraints.tightFor(width: 30, height: 28),
            padding: EdgeInsets.zero,
            // Keep remote focus attached while a refresh is in progress.
            onPressed: () {
              if (!_loading && _refreshTask == null) _refreshScores();
            },
            style: ButtonStyle(
                backgroundColor: WidgetStateProperty.resolveWith((states) =>
                    states.contains(WidgetState.focused)
                        ? Theme.of(context).colorScheme.primaryContainer
                        : null),
                foregroundColor: WidgetStateProperty.resolveWith((states) =>
                    states.contains(WidgetState.focused)
                        ? Theme.of(context).colorScheme.onPrimaryContainer
                        : interfaceColor(context, Colors.white54))),
            icon: const Icon(Icons.refresh, size: 14),
          )));
  void _toggleFavoritesFilter() => _setFavoritesFilter(_onlyFavorites
      ? SportsFavoritesFilter.all
      : SportsFavoritesFilter.favorites);

  void _setBrowseFavoritesFilter(SportsFavoritesFilter value) {
    if (_browseFavoritesFilter == value) return;
    setState(() {
      _browseFavoritesFilter = value;
      _scheduleBrowse.favoritesFilter = value;
      _updateFavoriteFeeds();
    });
  }

  void _setFavoritesFilter(SportsFavoritesFilter value) {
    if (_favoritesFilter == value) return;
    if (_verticalScroll.hasClients) _verticalScroll.jumpTo(0);
    setState(() {
      _favoritesFilter = value;
      _browseFavoritesFilter = value;
      _scheduleBrowse.favoritesFilter = value;
      _updateFavoriteFeeds();
      _heroGame = null;
    });
    _saveEventsSelection();
    _syncEventLeagueScope();
  }

  Widget _buildSportsOptions() => SizedBox(
      width: _tvNavigation ? 28 : 32,
      child: Focus(
          canRequestFocus: false,
          onFocusChange: (focused) {
            if (focused) _zone = 0;
          },
          child: IconButton(
              tooltip: 'Sports options',
              focusNode: _chipNode('options'),
              padding: EdgeInsets.zero,
              onPressed: _openOptions,
              icon: Icon(Icons.more_horiz,
                  size: 19, color: interfaceColor(context, Colors.white60)))));

  String _dayLabel(int offset) => switch (offset) {
        -1 => tr('Yesterday'),
        0 => tr('Today'),
        1 => tr('Tomorrow'),
        _ => DateFormat('EEE d MMM').format(sportsCalendarDay(_now, offset)),
      };

  Future<void> _chooseDay() async {
    final offset = await showSportsChoices(context,
        title: tr('Choose day'),
        selected: _dayOffset,
        choices: [
          for (final day in {for (var i = -1; i <= 6; i++) i, _dayOffset})
            SportsChoice(day, _dayLabel(day),
                DateFormat('EEEE d MMMM').format(sportsCalendarDay(_now, day)),
                icon: Icons.calendar_today_outlined)
        ]);
    if (offset != null && mounted) _setDay(offset);
  }

  String get _preferredPlaylistLabel {
    final id = _preferredPlaylistId;
    final match = id == null
        ? null
        : _storage.getPlaylists().where((p) => p.id == id).firstOrNull;
    return 'Preferred playlist: ${match?.name ?? 'Browsed playlist'}';
  }

  /// Channels the matcher indexes: the preferred playlist first, then the
  /// browsed one, so a game missing from the preferred playlist still finds
  /// a channel.
  List<Channel> _matchChannels(PlaylistManager playlist) =>
      SportsChannelMatcher.matchChannels(playlist,
          preferredId: _preferredPlaylistId);

  Future<void> _pickCardSize() async {
    final choice =
        await showSportsCardSizeSheet(context, selected: _cardSize);
    if (choice == null || !mounted || choice == _cardSize) return;
    setState(() => _cardSize = choice);
    await _storage.setSportsCardSize(choice);
  }

  Future<void> _pickPreferredPlaylist() async {
    final enabled = _storage.getPlaylists().where((p) => p.enabled).toList();
    final choice = await showSportsChoices(context,
        title: tr('Preferred playlist'),
        selected: _preferredPlaylistId ?? '',
        showSelection: true,
        choices: [
          const SportsChoice('', 'Browsed playlist',
              'Match whatever playlist is open.'),
          for (final p in enabled)
            SportsChoice(p.id, p.name,
                'Games are matched against this playlist first.'),
        ]);
    if (choice == null || !mounted) return;
    final id = choice.isEmpty ? null : choice;
    if (id == _preferredPlaylistId) return;
    setState(() {
      _preferredPlaylistId = id;
      // Reindex and forget results scored against the old channel list.
      _indexedPlaylistRevision = -1;
      _setMatchSession(SportsMatchSession());
    });
    _clearDiskIfKeyChanged();
    await _storage.setSportsPreferredPlaylistId(id);
    _releaseBrowse();
    if (mounted) unawaited(_load());
  }

  Future<void> _openOptions() async {
    final detailsGame = _events ? (_heroFocus.value ?? _heroGame) : null;
    final choice = await showSportsChoices(context,
        title: tr('Sports options'),
        selected: '',
        showSelection: false,
        choices: [
          if (detailsGame != null && !detailsGame.isGuideEvent)
            SportsChoice('details', 'Game details', detailsGame.title,
                icon: Icons.info_outline),
          SportsChoice(
              'scores',
              _hideScores ? tr('Show scores') : tr('Hide scores'),
              'Control score visibility while browsing.',
              icon: Icons.visibility_outlined),
          SportsChoice(
              'my-teams-scores',
              _hideMyTeamsScores
                  ? tr('Show My Teams scores')
                  : tr('Hide My Teams scores'),
              'Hide scores only for followed teams.',
              icon: Icons.visibility_outlined),
          SportsChoice(
              'odds',
              _showOdds ? tr('Hide betting lines') : tr('Show betting lines'),
              'The book\'s spread and total on game cards.',
              icon: Icons.show_chart),
          const SportsChoice('teams', 'Favorite teams & athletes',
              'Manage the teams and athletes highlighted in Sports.',
              icon: Icons.star_border),
          if (widget.onChooseChannel == null)
            const SportsChoice('standings', 'Standings',
                'Browse league tables and favorite teams.',
                icon: Icons.table_chart_outlined),
          const SportsChoice('leagues', sportsManageLeaguesLabel,
              'Choose your default leagues in Events & Schedule.',
              icon: Icons.tune),
          SportsChoice(
              'extras',
              'Online extras: ${_onlineExtras ? 'On' : 'Off'}',
              'Extra schedules and broadcast information.',
              icon: Icons.public),
          SportsChoice('cards',
              'Game card size: ${sportsCardSizeLabel(_cardSize)}',
              'Small, standard or large cards in Events.',
              icon: Icons.grid_view_outlined),
          SportsChoice('preferred', _preferredPlaylistLabel,
              "Match this playlist's channels first.",
              icon: Icons.playlist_play),
          const SportsChoice('mapping', 'Team mapping',
              'Propose a channel for the teams that play next, like the 49ers channel.',
              icon: Icons.subdirectory_arrow_right),
          const SportsChoice('sources', 'About sports data',
              'Where events and channel hints come from.',
              icon: Icons.info_outline),
        ]);
    if (!mounted) return;
    switch (choice) {
      case 'details':
        if (detailsGame != null) await _showGameDetails(detailsGame);
      case 'standings':
        _setGuideView('standings');
        _chipNode('view-standings').requestFocus();
      case 'teams':
        if (!_follows.isEmpty) {
          unawaited(_follows.rememberGames(_games).catchError((Object _) {}));
        }
        await _showSportsPanel<void>(
            (_) => SportsTeamsScreen(
                follows: _follows,
                favorites: true,
                panel: true,
                initialLeague: sportsLeagueById(_leagueFilter ?? '')),
            besidePreview: true);
        if (mounted) {
          setState(() {
            _browseSnapshot = null;
            _updateFavoriteFeeds();
          });
          _syncEventLeagueScope();
          if (_events) _resumeEvents();
        }
      case 'sources':
        await showSportsDialog<void>(
            context: context,
            builder: (context) => SportsCompactDialog(
                  title: 'About sports data',
                  actions: [
                    TextButton(
                        onPressed: () => popRouteIfCurrent(context),
                        child: const Text('Close'))
                  ],
                  child: const Text(
                      'Scores: ESPN. Optional extras include Jolpica F1 session calendars, NHL broadcasts, Sky Sports tennis listings, TheSportsDB schedules and TV listings, and RaceTV Guide motorsport calendars. Scheduled times are estimates; the channel guide can help identify early coverage.',
                      style: TextStyle(fontSize: 12, height: 1.4)),
                ));
      case 'scores':
        await _toggleScores();
      case 'my-teams-scores':
        await _toggleMyTeamsScores();
      case 'odds':
        await _toggleOdds();
      case 'leagues':
        await _editLeagues();
      case 'cards':
        await _pickCardSize();
      case 'preferred':
        await _pickPreferredPlaylist();
      case 'mapping':
        // A mapping is a team pick, so the board has to be matched again for
        // the cards to show what the exercise applied. Clearing goes through
        // the same screen, so reload and rematch either way; games already
        // answered are skipped by the batch plan.
        await showTeamChannelMapping(context);
        if (!mounted) return;
        _picks = SportsChannelPicks.load(_storage);
        _setMatchSession(SportsMatchSession());
        _lastMatchSignature = null;
        setState(() {});
        unawaited(_rematch());
      case 'extras':
        setState(() {
          _onlineExtras = !_onlineExtras;
          _extraKey = null;
          if (!_onlineExtras) {
            _leagueFilter = null;
            _sportFilter = null;
          }
        });
        _clearDiskIfKeyChanged();
        await _storage.setSportsOnlineExtras(_onlineExtras);
        if (mounted) unawaited(_load());
    }
  }

  // Keep useful labels on the smallest phones without compressing TV controls.
  bool get _splitEventActions =>
      _events && _narrow && MediaQuery.sizeOf(context).width < 360;

  Widget _buildEventFilterButton() => SizedBox(
      width: _tvNavigation ? 28 : 32,
      child: IconButton(
          key: const ValueKey('event-filters'),
          focusNode: _chipNode('event-filters'),
          padding: EdgeInsets.zero,
          tooltip: 'Filters: ${_timeFilter.label} · ${_channelFilter.label}',
          color: _timeFilter != SportsTimeFilter.all || _withChannel
              ? Theme.of(context).colorScheme.primary
              : null,
          icon: const Icon(Icons.tune, size: 18),
          onPressed: () => showSportsEventFilters(context,
              time: _timeFilter,
              channels: _channelFilter,
              onTime: _setTimeFilter,
              onChannels: (mode) => unawaited(_setChannelFilter(mode)))));

  Widget _buildDayPicker() => SizedBox(
      width: _tvNavigation ? 28 : 32,
      child: IconButton(
          key: const ValueKey('sports-day'),
          focusNode: _chipNode(_dayChipId),
          padding: EdgeInsets.zero,
          tooltip:
              'Date: ${_dayLabel(_dayOffset)} · ${DateFormat('d MMM').format(_day)}',
          color: _dayOffset == 0 ? null : Theme.of(context).colorScheme.primary,
          icon: Badge(
              isLabelVisible: _dayOffset != 0,
              child: const Icon(Icons.calendar_today_outlined, size: 18)),
          onPressed: _chooseDay));

  /// One control for leagues: what to show, not how to filter results.
  Widget _buildLeaguesGear() => SizedBox(
      width: _tvNavigation ? 28 : 32,
      child: IconButton(
          key: const ValueKey('leagues-gear'),
          focusNode: _chipNode('leagues-gear'),
          padding: EdgeInsets.zero,
          tooltip: 'Leagues to show',
          icon: const Icon(Icons.settings_outlined, size: 18),
          onPressed: _editLeagues));

  Future<void> _activatePreview(SportsGame game) async {
    final channel = game.league.id == kNflRedZoneLeague.id
        ? _redZoneChannel()
        : preferredPlaybackChannel(
                _matches[_gameKey(game)] ?? const [], _channelFilter)
            ?.channel;
    if (channel == null) return _openGame(game);
    await _setPreview(game, channel);
  }

  Widget _buildLoadingStatus() => ValueListenableBuilder<bool>(
        valueListenable: _viewActive,
        builder: (context, active, _) => SportsActivityStatus(
            key: const ValueKey('sports-status-slot'),
            compact: true,
            scores: _scoreActivity,
            channels: _channelActivity,
            reason: _activityReason,
            moreEvents: _moreEventsActivity,
            loadingEvents: _loading,
            checkingChannels: _matching,
            hasUsableEvents: _sections.any((s) => s.games.any((g) =>
                (_matches[_gameKey(g)] ?? const <ChannelMatch>[]).isNotEmpty)),
            eventError: _scoreError,
            channelError: _channelError,
            pull: _pullActivity,
            active: active,
            eventCount: _games.length,
            // Completed answers, not the work left: during a silent refresh
            // `_checkedGames` shrinks for a moment and would otherwise report
            // "not all checked" without anything actually missing.
            checkedCount: _answeredGameCount,
            error: _channelError ?? _scoreError,
            refreshButton: _buildScoreRefresh()),
      );

  Widget _buildBody(List<_Section> sections, SportsGame? preview) => Listener(
        onPointerDown: (_) => _lockBrowse(),
        onPointerSignal: (_) => _lockBrowse(),
        child: NotificationListener<ScrollStartNotification>(
          onNotification: (notification) {
            if (notification.dragDetails != null) _lockBrowse();
            return false;
          },
          child: _buildEventScroll(sections, preview),
        ),
      );

  Widget _buildRefreshControl() => SportsRefreshControl(
        key: const ValueKey('sports-pull-refresh'),
        externalStatus: true,
        onPullChanged: (label) {
          if (mounted) _pullActivity.value = label;
        },
        onRefresh: _loading && _refreshTask == null
            ? null
            : () async {
                await _refreshScores();
                return _scoreError == null;
              },
      );

  static const _eventScrollPhysics = BouncingScrollPhysics(
    parent: AlwaysScrollableScrollPhysics(),
  );

  Widget _buildEventScroll(List<_Section> sections, SportsGame? preview) {
    if ((_loading && sections.isEmpty) ||
        (_withChannel && _matching && sections.isEmpty)) {
      return CustomScrollView(
        key: const PageStorageKey('sports-events'),
        controller: _verticalScroll,
        scrollCacheExtent:
            _tvNavigation ? const ScrollCacheExtent.pixels(48) : null,
        physics: _eventScrollPhysics,
        slivers: [
          _buildRefreshControl(),
          SliverFillRemaining(
            hasScrollBody: false,
            child: SportsEventsLoading(
                scores: _scoreActivity,
                channels: _channelActivity,
                eventCount: _games.length),
          ),
        ],
      );
    }
    if (sections.isEmpty) {
      return CustomScrollView(
          key: const PageStorageKey('sports-events'),
          controller: _verticalScroll,
          scrollCacheExtent:
              _tvNavigation ? const ScrollCacheExtent.pixels(48) : null,
          physics: _eventScrollPhysics,
          slivers: [
            _buildRefreshControl(),
            SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_error != null ? Icons.cloud_off : Icons.event_busy,
                          size: 44,
                          color: interfaceColor(context, Colors.white38)),
                      const SizedBox(height: 10),
                      Text(
                          (_error != null
                                  ? 'Some event feeds are unavailable.\nRefresh to retry, or open the info button beside refresh.'
                                  : null) ??
                              _channelError ??
                              (_onlyFavorites && !_games.any(_isFavoriteGame)
                                  ? _favoritesFilter.emptySelectionMessage(
                                          hasTeams: !_follows.isEmpty) ??
                                      'No favorites match these filters'
                                  : _timeFilter != SportsTimeFilter.all
                                      ? 'No ${_timeFilter.label.toLowerCase()} events for these filters'
                                      : _withChannel && _games.isNotEmpty
                                          ? tr(
                                              'No games with a matched channel')
                                          : tr(
                                              'No games on this day for your leagues')),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: interfaceColor(context, Colors.white70),
                              fontSize: 16)),
                      if (_onlyFavorites) ...[
                        const SizedBox(height: 10),
                        TextButton.icon(
                            onPressed: _toggleFavoritesFilter,
                            icon: const Icon(Icons.star_border, size: 18),
                            label: const Text('Show all events')),
                      ],
                      if (_error != null || _channelError != null) ...[
                        const SizedBox(height: 14),
                        SportsChip(
                          focusNode: _chipNode('retry-scores'),
                          label: tr('Retry'),
                          icon: Icons.refresh,
                          selected: false,
                          onFocus: () => _zone = _firstRowZone,
                          onTap: () => unawaited(_refreshScores()),
                        ),
                      ] else if (_nextGame != null) ...[
                        const SizedBox(height: 14),
                        SportsChip(
                          focusNode: _chipNode('nextgame'),
                          label: tr('Next game: {date}', {
                            'date': DateFormat('EEE d MMM').format(_nextGame!),
                          }),
                          icon: Icons.event,
                          selected: false,
                          onFocus: () => _zone = _firstRowZone,
                          onTap: _jumpToNextGame,
                        ),
                      ] else if (_error == null && _nextGameLooked) ...[
                        const SizedBox(height: 4),
                        Text(
                            tr('No upcoming games listed yet for this league.'),
                            style: TextStyle(
                                color: interfaceColor(context, Colors.white38),
                                fontSize: 13)),
                      ] else if (_error == null) ...[
                        const SizedBox(height: 4),
                        Text(
                            _timeFilter != SportsTimeFilter.all
                                ? 'Choose All events under Showing to include other start times.'
                                : _withChannel && _games.isNotEmpty
                                    ? tr(
                                        'Turn off With channel to see all games.')
                                    : tr(
                                        'Try another day, or add leagues in Sports options.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: interfaceColor(context, Colors.white38),
                                fontSize: 13)),
                      ],
                    ],
                  ),
                ))
          ]);
    }
    if (_verticalGames) {
      return CustomScrollView(
        key: const PageStorageKey('sports-events'),
        physics: _eventScrollPhysics,
        controller: _verticalScroll,
        scrollCacheExtent:
            _tvNavigation ? const ScrollCacheExtent.pixels(48) : null,
        slivers: [
          _buildRefreshControl(),
          const SliverToBoxAdapter(child: SizedBox(height: 4)),
          for (var i = 0; i < sections.length; i++) ...[
            SliverToBoxAdapter(
                key: ValueKey('heading-${sections[i].id}'),
                child: SizedBox(
                    height: _verticalHeadingHeight,
                    child: _buildSection(sections[i], preview,
                        headingOnly: true))),
            SliverFixedExtentList(
              key: ValueKey('events-${sections[i].id}'),
              itemExtent: _verticalCardExtent,
              delegate: SliverChildBuilderDelegate(
                  (context, index) => _buildGameCard(
                      sections[i].games[index],
                      sections[i],
                      preview,
                      _firstRowZone + i), findChildIndexCallback: (key) {
                return sections[i].cardIndices[key];
              }, childCount: sections[i].games.length),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ],
      );
    }
    return CustomScrollView(
      key: const PageStorageKey('sports-events'),
      controller: _verticalScroll,
      scrollCacheExtent:
          _tvNavigation ? const ScrollCacheExtent.pixels(48) : null,
      physics: _eventScrollPhysics,
      slivers: [
        _buildRefreshControl(),
        SliverPadding(
          padding: EdgeInsets.only(bottom: _groupedBySport ? 16 : 32),
          // Fixed row geometry lets remote navigation reveal an unbuilt row.
          // Only visible rows (and the focused row) need widgets and layout.
          sliver: _groupedBySport && !_touch
              ? SliverFixedExtentList(
                  itemExtent: _horizontalSectionExtent,
                  delegate: SliverChildBuilderDelegate(
                    (_, index) => _RetainedSportsRow(
                      key: ValueKey('sports-section-${sections[index].id}'),
                      child: _buildSection(sections[index], preview),
                    ),
                    childCount: sections.length,
                    findChildIndexCallback: (key) {
                      final index = sections.indexWhere(
                          (s) => ValueKey('sports-section-${s.id}') == key);
                      return index < 0 ? null : index;
                    },
                  ),
                )
              : SliverList.builder(
                  itemCount: sections.length,
                  findChildIndexCallback: (key) {
                    final index =
                        sections.indexWhere((s) => _rowKeys[s.id] == key);
                    return index < 0 ? null : index;
                  },
                  itemBuilder: (_, index) =>
                      _buildSection(sections[index], preview),
                ),
        ),
      ],
    );
  }

  /// Reveal an unbuilt neighbouring card before moving focus along a lazy event row,
  /// preventing traversal into a different sport.
  KeyEventResult _onRowKey(_Section s, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    _navigationRevision++;
    final pending = _pendingRowFocus;
    if (pending != null) {
      s = _sections.where((row) => row.id == pending.section).firstOrNull ?? s;
      if (pending.heading) return _onHeadingKey(s, event);
    }
    if (_tvNavigation &&
        (event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.arrowDown)) {
      if (!_groupedBySport &&
          event.logicalKey == LogicalKeyboardKey.arrowUp &&
          _liveAllStep(-1, _sections)) {
        return KeyEventResult.handled;
      }
      _moveEventRow(
          s, event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1);
      return KeyEventResult.handled;
    }
    final delta = event.logicalKey == LogicalKeyboardKey.arrowRight
        ? 1
        : event.logicalKey == LogicalKeyboardKey.arrowLeft
            ? -1
            : 0;
    if (delta == 0) return KeyEventResult.ignored;
    final i = s.games.indexWhere((g) => pending == null
        ? (_cardNodes[s.cardKey(g)]?.hasFocus ?? false)
        : s.cardKey(g) == pending.key);
    // A refresh or reorder can retire the focused card mid-hold, leaving
    // the row unable to place it. Stay put rather than fall through to
    // default traversal, which flings focus to a distant row — horizontal
    // movement here belongs to the row, same as its ends below.
    if (i < 0) return KeyEventResult.handled;
    final target = i + delta;
    if (_tvNavigation && target < 0) {
      _pendingRowFocus = null;
      if (_groupedBySport) {
        _focusRowHeading(s);
      } else {
        _chipNode('refresh').requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (_tvNavigation && target < s.games.length) {
      _focusRowCard(s, target);
      return KeyEventResult.handled;
    }
    // Row ends: stay put rather than leave the row.
    if (target < 0 || target >= s.games.length) return KeyEventResult.handled;
    final node = _cardNode(s.cardKey(s.games[target]));
    void focus() {
      final ctx = node.context;
      if (ctx == null) return;
      node.requestFocus();
      // Jump directly to the focused card.
      Scrollable.ensureVisible(ctx,
          alignmentPolicy: delta > 0
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    }

    if (sportsFocusAttached(node)) {
      focus();
    } else {
      final c = _rowScrolls[s.id];
      if (c != null && c.hasClients) {
        final p = c.position;
        c.jumpTo((p.pixels + delta * (_rowCardWidth + 12))
            .clamp(p.minScrollExtent, p.maxScrollExtent));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) focus();
      });
    }
    return KeyEventResult.handled;
  }

  /// The rows a card, the preview, a tap and the hold menu act on. A game
  /// answered by a saved pick or a Team mapping is never re-scored, so with no
  /// scored rows these fall back to what the card knows: both mapped feeds when
  /// the game has two, so the hold menu can switch between them.
  List<ChannelMatch>? _rowsFor(SportsGame game) {
    final scored = _matches[_gameKey(game)];
    if (scored != null && scored.isNotEmpty) return scored;
    final feeds = _mappedFeeds(game);
    if (feeds != null) {
      final home = ChannelMatch(feeds.home, MatchReason.teamFeed, 1000,
          detail: game.home.name);
      final away = ChannelMatch(feeds.away, MatchReason.teamFeed, 999,
          detail: game.away.name);
      final chosen = _chosenFeed(game)?.id;
      return chosen == away.channel.id ? [away, home] : [home, away];
    }
    final shown = _displayedMatch(game, _previewGame);
    return shown == null ? scored : [shown];
  }

  List<ChannelMatch>? _heroMatches(SportsGame hero, SportsGame? preview) {
    final rows = _rowsFor(hero);
    if (rows == null) return null;
    return _channelFilter == SportsChannelFilter.matched
        ? rows.where((m) => m.isConfident).toList()
        : rows;
  }

  ChannelMatch? _displayedMatch(SportsGame game, SportsGame? preview,
      [List<ChannelMatch>? matches]) {
    // The RedZone card is the channel itself, so that channel is its match.
    if (game.league.id == kNflRedZoneLeague.id) {
      final channel = _redZoneChannel();
      if (channel != null) {
        return ChannelMatch(channel, MatchReason.pick, 100, detail: 'RedZone');
      }
    }
    final savedId = _picks.channelIdFor(game);
    final playing = preview != null && _gameKey(preview) == _gameKey(game)
        ? _previewChannel
        : null;
    // A feed chosen from the both-feeds question is what this fixture plays
    // now, unless an explicit pick for the game replaced it.
    final chosen = _picks.gamePickFor(game) == null ? _chosenFeed(game) : null;
    // Playing or not, the feed chosen here is what this fixture plays. The
    // home team's mapping below would otherwise name a channel the card is
    // not on, which is the same lie in reverse.
    if (chosen != null) {
      return ChannelMatch(chosen, MatchReason.teamFeed, 1000);
    }
    // A saved pick is the viewer's own choice for this team or series, and the
    // channel is known without reading any guide: show it at once. Waiting for
    // the match pass here left a mapped team's card on "Waiting for guide" on
    // every cold reload, which is the wait the mapping was meant to remove.
    final saved = _mappedChannel(game);
    if (saved != null && playing?.id != saved.id) {
      return ChannelMatch(saved, MatchReason.pick, 1000);
    }
    return displayedSportsChannel(
        matches ?? _matches[_gameKey(game)] ?? const [], _channelFilter,
        playing: playing, savedId: savedId);
  }

  Widget _buildGameCard(
          SportsGame g, _Section s, SportsGame? preview, int zoneIndex) =>
      _GameCard(
        fillWidth: _verticalGames,
        compact: _compactCards,
        scale: _cardScale,
        key: ValueKey('card-${s.cardKey(g)}'),
        focusNode: _cardNode(s.cardKey(g)),
        game: g,
        match: _displayedMatch(g, preview),
        chooseFeed: _awaitingFeed(g),
        matching: _pending(g),
        matchStage: _channelStage,
        matchError: _channelError,
        hasCheckedCandidates: _matches.containsKey(_gameKey(g)),
        hideScores: _hideScoresFor(g),
        showOdds: _showOdds,
        starred: _follows.involves(g),
        previewing: preview != null && _gameKey(preview) == _gameKey(g),
        onFocus: () {
          _lockBrowse();
          _zone = zoneIndex;
          _lastCardInRow[s.id] = s.cardKey(g);
          _focusedSectionId = s.id;
          _focusedCardKey = _gameKey(g);
          if (!_verticalGames) _ensureRowVisible(s.id);
          if (_heroGame != g) {
            _heroGame = g;
            _queueListings(g);
          }
        },
        onTap: () => _activateGame(g),
        onHold: () => _openGame(g),
      );

  Widget _buildSection(_Section s, SportsGame? preview,
      {bool headingOnly = false}) {
    final tokens = SurfaceTokens.forStyle(
        context.read<AppPreferences>().surfaceStyle);
    final rowKey = _rowKeys[s.id] ??= GlobalKey();
    final zoneIndex = _firstRowZone + _sections.indexWhere((x) => x.id == s.id);
    return Padding(
      key: rowKey,
      padding: EdgeInsets.only(bottom: headingOnly ? 0 : _sportSectionGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height:
                headingOnly ? _verticalHeadingHeight - 2 : _sportHeadingHeight,
            child: _groupedBySport
                ? Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => _onHeadingKey(s, event),
                    child: InkWell(
                      // The My Teams heading is not a sport and selects
                      // nothing: tapping it drops into its first card, and it
                      // carries a star instead of a sport icon.
                      key: ValueKey(s.isMyTeams
                          ? 'my-teams-heading'
                          : 'sport-heading:${s.id.substring(6)}'),
                      focusNode: _chipNode(s.id),
                      onFocusChange: (focused) {
                        if (focused) {
                          _lockBrowse();
                          _zone = zoneIndex;
                          _focusedSectionId = s.id;
                          _ensureRowVisible(s.id);
                        }
                      },
                      onTap: () => s.isMyTeams
                          ? _focusRowCard(s, 0)
                          : _selectSport(s.id.substring(6)),
                      child: ListenableBuilder(
                        listenable: _chipNode(s.id),
                        builder: (context, child) {
                          final focused = _chipNode(s.id).hasFocus;
                          final accent = Theme.of(context).colorScheme.primary;
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              color: focused
                                  ? accent.withValues(alpha: 0.18)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(tokens
                                  .blockRadius),
                              border: Border.all(
                                color: focused ? accent : Colors.transparent,
                              ),
                              boxShadow: focused && tokens.focusGlowBlur > 0
                                  ? [
                                      BoxShadow(
                                          color: accent.withValues(
                                              alpha:
                                                  tokens.focusGlowAlpha),
                                          blurRadius: tokens.focusGlowBlur)
                                    ]
                                  : const [],
                            ),
                            child: child,
                          );
                        },
                        child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(children: [
                              Icon(
                                  s.isMyTeams
                                      ? Icons.star
                                      : sportIcon(s.id.substring(6)),
                                  size: 18,
                                  color: Theme.of(context).colorScheme.primary),
                              const SizedBox(width: 7),
                              Expanded(
                                  child: Text(s.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: _compactCards ? 13.5 : 16,
                                          fontWeight: FontWeight.w600))),
                            ])),
                      ),
                    ))
                : Row(
                    children: [
                      Expanded(
                          child: Text(s.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: _compactCards ? 13.5 : 17,
                                  fontWeight: FontWeight.w700,
                                  color:
                                      interfaceColor(context, Colors.white)))),
                      const SizedBox(width: 8),
                      Text('${s.games.length}',
                          style: TextStyle(
                              fontSize: 15,
                              color: interfaceColor(context, Colors.white54))),
                      if (s.id == 'live' && _showLiveAll) ...[
                        const SizedBox(width: 14),
                        SportsChip(
                          focusNode: _chipNode(_liveAllId),
                          label: tr('See all · stats'),
                          icon: Icons.view_list,
                          compact: true,
                          selected: false,
                          onFocus: () {
                            _zone = zoneIndex;
                            precacheLeagueBackdrop(
                                context, s.games.first.league);
                          },
                          onTap: _openLiveList,
                        ),
                      ],
                    ],
                  ),
          ),
          SizedBox(height: headingOnly ? 2 : _sportHeadingGap),
          if (headingOnly)
            const SizedBox.shrink()
          else if (_verticalGames)
            Column(children: [
              for (final g in s.games) _buildGameCard(g, s, preview, zoneIndex),
            ])
          else
            SizedBox(
              height: _rowCardHeight + 6,
              child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) => _onRowKey(s, event),
                  child: ListView.builder(
                      key: PageStorageKey('sports-row-${s.id}'),
                      controller: _rowScrolls[s.id] ??=
                          SportsScrollController(),
                      scrollDirection: Axis.horizontal,
                      scrollCacheExtent: _tvNavigation
                          ? const ScrollCacheExtent.pixels(48)
                          : null,
                      clipBehavior: Clip.none,
                      itemExtent: _rowCardWidth + 12,
                      itemCount: s.games.length,
                      findChildIndexCallback: (key) {
                        return s.cardIndices[key];
                      },
                      itemBuilder: (context, index) {
                        final g = s.games[index];
                        return _GameCard(
                            fillWidth: _verticalGames,
                            compact: _compactCards,
                            key: ValueKey('card-${s.cardKey(g)}'),
                            focusNode: _cardNode(s.cardKey(g)),
                            game: g,
                            match: _displayedMatch(g, preview),
                            chooseFeed: _awaitingFeed(g),
                            matching: _pending(g),
                            matchStage: _channelStage,
                            matchError: _channelError,
                            hasCheckedCandidates:
                                _matches.containsKey(_gameKey(g)),
                            hideScores: _hideScoresFor(g),
                            showOdds: _showOdds,
                            starred: _follows.involves(g),
                            previewing: preview != null &&
                                _gameKey(preview) == _gameKey(g),
                            onFocus: () {
                              _lockBrowse();
                              _zone = zoneIndex;
                              _lastCardInRow[s.id] = s.cardKey(g);
                              _focusedSectionId = s.id;
                              _focusedCardKey = _gameKey(g);
                              _ensureRowVisible(s.id);
                              if (_heroGame != g) {
                                _heroGame = g;
                                _queueListings(g);
                              }
                            },
                            onTap: () => _activateGame(g),
                            onHold: () => _openGame(g));
                      })),
            ),
        ],
      ),
    );
  }
}

/// Keep the actively browsed row mounted if a refresh moves it outside the
/// viewport. Offscreen, unfocused sports remain lazy even while matching.
class _RetainedSportsRow extends StatefulWidget {
  const _RetainedSportsRow({super.key, required this.child});
  final Widget child;
  @override
  State<_RetainedSportsRow> createState() => _RetainedSportsRowState();
}

class _RetainedSportsRowState extends State<_RetainedSportsRow>
    with AutomaticKeepAliveClientMixin {
  bool _focused = false;
  @override
  bool get wantKeepAlive => _focused;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (_focused == focused) return;
        _focused = focused;
        updateKeepAlive();
      },
      child: widget.child,
    );
  }
}

// =================================================================== widgets

String _timeLabel(DateTime utc) => TimeFormat.hm.format(utc.toLocal());

/// What a not-yet-started card shows: the start time — except golf, which
/// ESPN dates at midnight with no tee time; it reads "Oct 15 – 18" (US
/// Eastern dates, see SportsService._tournamentDay).
String _preLabel(SportsGame g) {
  if (isFormulaOne(g)) {
    return '${isF1BuildUp(g, DateTime.now()) ? "Build-up · " : ""}${_timeLabel(g.start)}';
  }
  final end = g.end;
  if (end == null) return _timeLabel(g.start);
  DateTime eastern(DateTime utc) => utc.subtract(const Duration(hours: 4));
  final a = eastern(g.start);
  final b = eastern(end);
  final first = DateFormat.MMMd().format(a);
  if (a.year == b.year && a.month == b.month && a.day == b.day) return first;
  return '$first – ${a.month == b.month ? DateFormat.d().format(b) : DateFormat.MMMd().format(b)}';
}

/// Golf / racing card body: the event's name, then the top two — or,
/// before it starts (or with scores hidden), the session and venue.
class _EventCardBody extends StatelessWidget {
  const _EventCardBody(
      {required this.game, required this.hideScores, this.compact = false});
  final SportsGame game;
  final bool hideScores;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ev = game.event;
    final leaders =
        hideScores ? const <SportsEventEntry>[] : (ev?.leaders ?? const []);
    var details = [
      if (ev?.session != null) trSports(ev!.session!),
      if (ev?.venue != null) ev!.venue!,
    ].join(' · ');
    // Golf lists no course; the network is the next useful thing.
    if (game.isGuideEvent) {
      details =
          '${_timeLabel(game.start)} – ${_timeLabel(game.end!)} · Channel guide';
    }
    if (details.isEmpty) details = game.broadcasts.take(2).join(' · ');
    if (game.guideProgrammes.length > 1) {
      details = '$details · ${game.guideProgrammes.length} broadcasts';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(game.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: sportsLandscape(context) ? 14 : 16,
                fontWeight: FontWeight.w700,
                color: interfaceColor(context, Colors.white))),
        const SizedBox(height: 3),
        if (leaders.isEmpty)
          Text(details,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: sportsLandscape(context) ? 11 : 12,
                  color: interfaceColor(context, Colors.white60)))
        else
          for (final e in leaders.take(2))
            _EventLeaderLine(
                entry: e,
                fontSize: sportsLandscape(context) ? 11.5 : 12.5,
                flagSize: 13),
      ],
    );
  }
}

class _EventLeaderLine extends StatelessWidget {
  const _EventLeaderLine(
      {required this.entry, required this.fontSize, required this.flagSize});
  final SportsEventEntry entry;
  final double fontSize;
  final double flagSize;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        fontSize: fontSize, color: interfaceColor(context, Colors.white));
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Row(
        children: [
          SizedBox(
            width: fontSize * 2.2,
            child: Text(entry.position,
                style: style.copyWith(
                    color: interfaceColor(context, Colors.white54))),
          ),
          if (entry.flagUrl != null) ...[
            CachedNetworkImage(
              imageUrl: sportsLogoUrl(entry.flagUrl, size: 64) ?? '',
              width: flagSize * 1.4,
              height: flagSize,
              fit: BoxFit.cover,
              memCacheWidth: 64,
              errorWidget: (_, __, ___) => SizedBox(width: flagSize * 1.4),
            ),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style.copyWith(fontWeight: FontWeight.w700)),
          ),
          if (entry.value != null)
            Text(entry.value!,
                style: style.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
  }
}

/// A persistent channel preview. Focus shows a game's details; tapping or
/// pressing OK starts its channel. The player stays mounted as focus moves.
class _Hero extends StatelessWidget {
  const _Hero(
      {super.key,
      this.replays = false,
      this.standings = false,
      required this.game,
      required this.matches,
      required this.matching,
      required this.hideScores,
      this.showOdds = true,
      required this.playing,
      this.touch = false,
      this.narrow = false,
      this.sidebar = false,
      this.compact = false,
      this.chooseFeed = false,
      this.onVideoTap,
      this.activity,
      this.agenda});
  final bool replays, standings;
  final SportsGame? game;
  final List<ChannelMatch>? matches;
  final bool matching,
      chooseFeed,
      hideScores,
      showOdds,
      playing,
      touch,
      narrow,
      sidebar,
      compact;
  final VoidCallback? onVideoTap;
  final Widget? activity;

  /// Live and upcoming games in start order, for the preview column.
  final Widget? agenda;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final g = game;
        final playingChannel =
            playing ? (context.read<PlaybackService>().currentChannel) : null;
        final channel = playingChannel ?? matches?.firstOrNull?.channel;
        final score = g != null &&
                !hideScores &&
                g.state != GameState.pre &&
                !g.league.isField
            ? '${g.first.score ?? '-'} – ${g.second.score ?? '-'}'
            : null;
        final status = g == null
            ? ''
            : g.state == GameState.pre
                ? _preLabel(g)
                : trSports(g.statusText);
        final videoWidth = sidebar
            ? constraints.maxWidth
            : narrow
                ? MediaQuery.sizeOf(context).width - 24
                : 168.0 * 16 / 9;
        final videoHeight = compact ? 64.0 : videoWidth * 9 / 16;
        final video = PreviewPlayerControls(
          active: playing,
          onFullscreen: onVideoTap,
          child: Container(
            key: const ValueKey('sports-channel-box'),
            width: videoWidth,
            height: videoHeight,
            decoration: BoxDecoration(
                color: Colors.black,
                border: Border.all(
                    color: interfaceColor(context, const Color(0xFF303945)))),
            child: Padding(
              padding: const EdgeInsets.all(1),
              // Keep the video at a stable position and keyed by channel.
              // Score/focus refreshes must not recreate its platform view.
              child: playingChannel != null
                  ? VideoPlayerPane(
                      key: ValueKey(playingChannel.id),
                      showEpgBar: false,
                      showControls: false)
                  : Center(
                      child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(
                            channel == null || chooseFeed
                                ? Icons.live_tv
                                : Icons.play_circle_outline,
                            color: Colors.white54,
                            size: narrow ? 24 : 32),
                        const SizedBox(height: 5),
                        Text(
                            chooseFeed
                                ? tr('Two feeds · Choose')
                                : channel?.name ??
                                    (g == null
                                        ? tr('Channel preview')
                                        : matching
                                            ? tr('Finding channel…')
                                            : tr('Choose a channel')),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12)),
                        if (channel != null && !narrow && !chooseFeed)
                          Text(tr('Ready to play'),
                              style: const TextStyle(
                                  color: Colors.white38, fontSize: 11)),
                      ]),
                    )),
            ),
          ),
        );
        final guide = playingChannel == null
            ? null
            : context
                .watch<EpgService>()
                .getCurrentProgram(playingChannel.epgId);
        final title = g?.title ??
            guide?.title ??
            playingChannel?.name ??
            (replays
                ? 'Choose a replay'
                : standings
                    ? tr('Channel preview')
                    : tr('Choose a game'));
        final subtitle = g == null
            ? (playingChannel?.name ??
                (replays
                    ? 'Select a program to preview'
                    : standings
                        ? 'Select a channel in Events or Schedule'
                        : 'Select an event to preview'))
            : [g.league.shortName, status]
                .where((s) => s.isNotEmpty)
                .join(' · ');
        final tournament = g?.event?.title;
        final summary = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!narrow) ...[
              Text(
                  tournament ??
                      g?.league.name ??
                      (playing ? 'NOW PLAYING' : 'CHANNEL PREVIEW'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      color: interfaceColor(context, Colors.white54),
                      fontWeight: FontWeight.w500,
                      letterSpacing: .3)),
              const SizedBox(height: 6),
            ],
            Text(title,
                key: const ValueKey('sports-preview-title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: narrow
                        ? 12.5
                        : sidebar
                            ? (touch ? 14 : 16)
                            : 21,
                    height: 1.15,
                    fontWeight: FontWeight.w600,
                    color: interfaceColor(context, const Color(0xFFEAF0F6)))),
            const SizedBox(height: 4),
            Row(children: [
              if (score != null) ...[
                Text(score,
                    style: TextStyle(
                        fontSize: narrow ? 12 : 16,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color:
                            interfaceColor(context, const Color(0xFFEAF0F6)))),
                const SizedBox(width: 7),
              ],
              Expanded(
                  child: Text(subtitle,
                      maxLines: narrow ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: narrow ? 10.5 : 12,
                          height: 1.2,
                          color: interfaceColor(context, Colors.white60)))),
            ]),
            if (!narrow && g != null && playingChannel != null) ...[
              const SizedBox(height: 7),
              Text(playingChannel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      color: interfaceColor(context, Colors.white54))),
            ],
          ],
        );
        if (sidebar) {
          return Column(
              key: const ValueKey('sports-preview'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                    child: SingleChildScrollView(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        video,
                        Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: summary),
                        if (g != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: SportsHeroDetails(
                                  game: g,
                                  hideScores: hideScores,
                                  showOdds: showOdds)),
                        if (agenda != null)
                          Padding(
                              key: const ValueKey('sports-preview-agenda-slot'),
                              padding: const EdgeInsets.only(top: 12),
                              child: agenda!),
                      ]),
                )),
                if (activity != null)
                  Padding(
                      key: const ValueKey('sports-preview-footer'),
                      padding: const EdgeInsets.only(top: 4, bottom: 4),
                      child: activity),
              ]);
        }
        if (narrow) {
          // Both columns have a stable height: score/loading updates cannot shift
          // the events underneath, and the video remains the same size and position.
          final summaryHeight = compact
              ? 0.0
              : (MediaQuery.textScalerOf(context).scale(12.5) * 4.2)
                  .clamp(54.0, double.infinity);
          return SizedBox(
            key: const ValueKey('sports-preview'),
            height: videoHeight + summaryHeight,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  video,
                  if (!compact)
                    SizedBox(
                        height: summaryHeight,
                        child: Row(children: [
                          Expanded(child: summary),
                          if (activity != null)
                            Container(
                                width: MediaQuery.sizeOf(context).width < 370
                                    ? 118
                                    : 130,
                                margin: const EdgeInsets.only(left: 10),
                                padding: const EdgeInsets.only(left: 9),
                                decoration: BoxDecoration(
                                    border: Border(
                                        left: BorderSide(
                                            color: interfaceColor(context,
                                                const Color(0xFF232B34))))),
                                child: activity),
                        ])),
                ]),
          );
        }
        return SizedBox(
          key: const ValueKey('sports-preview'),
          height: 168,
          child: Row(children: [
            video,
            Expanded(
                child: Padding(
              padding: const EdgeInsets.only(left: 18),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (activity != null)
                      Align(
                          alignment: Alignment.topRight,
                          child: SizedBox(width: 200, child: activity)),
                    Expanded(
                        child: Align(
                            alignment: Alignment.centerLeft, child: summary)),
                  ]),
            )),
          ]),
        );
      });
}

class _GameCard extends StatefulWidget {
  const _GameCard({
    super.key,
    required this.focusNode,
    required this.game,
    required this.match,
    this.chooseFeed = false,
    required this.matching,
    required this.matchStage,
    this.matchError,
    this.hasCheckedCandidates = false,
    required this.hideScores,
    this.showOdds = true,
    required this.starred,
    required this.previewing,
    required this.onFocus,
    required this.onTap,
    required this.onHold,
    this.fillWidth = false,
    this.compact = false,
    this.scale = 1,
  });

  final bool fillWidth;
  final bool compact;

  /// Card size multiplier from Sports options (1 = standard).
  final double scale;
  static const double landscapeWidth = 216;
  /// Tall enough for the "now on that channel" line under a suggestion:
  /// the label is 12px and the rest of the card already fills 91 of 96.
  static const double landscapeHeight = 114;
  static const double compactHeight = 110;
  static const double compactWidth = 236;
  static const double width = 256;
  static const double height = 124;

  final FocusNode focusNode;
  final SportsGame game;
  final ChannelMatch? match;

  /// Two mapped feeds and no answer yet: the footer asks which one rather than
  /// naming either as if the viewer had chosen it.
  final bool chooseFeed;
  final bool matching;
  final ValueListenable<SportsWorkStage?> matchStage;
  final String? matchError;
  final bool hasCheckedCandidates;
  final bool hideScores;

  /// Sports options: the book's line, drawn between the matchup and the
  /// channel line, where it can never push those two apart.
  final bool showOdds;

  /// One of My Teams plays.
  final bool starred;

  /// Its channel is playing in the hero.
  final bool previewing;
  final VoidCallback onFocus;
  final VoidCallback onTap;
  final VoidCallback onHold;

  @override
  State<_GameCard> createState() => _GameCardState();
}

class _GameCardState extends State<_GameCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final dense = sportsLandscape(context);
    final scheme = Theme.of(context).colorScheme;
    final tokens = SurfaceTokens.forStyle(
        context.watch<AppPreferences>().surfaceStyle);
    final frameWidth =
        _focused ? tokens.focusBorderWidth : (widget.previewing ? 1.5 : 1.0);
    final frameInset = frameWidth - 1;
    final channelColor = widget.chooseFeed
        ? interfaceColor(context, const Color(0xFFE7B76A))
        : widget.match == null
            ? interfaceColor(context, Colors.white54)
            : widget.match!.isConfident
                ? scheme.primary
                : interfaceColor(context, const Color(0xFFE7B76A));
    final g = widget.game;
    final live = g.isLive;
    final showScore = g.state != GameState.pre && !widget.hideScores;
    final oddsLine = widget.showOdds ? sportsOddsLine(g.odds) : null;
    final status = switch (g.state) {
      GameState.pre => _preLabel(g),
      GameState.live =>
        g.statusText.isEmpty ? tr('LIVE') : trSports(g.statusText),
      GameState.post =>
        g.statusText.isEmpty ? tr('Final') : trSports(g.statusText),
    };
    // Live cards show who has the ball and the spot ("2nd & 7 at NE 32")
    // on its own line: appended to the status row it was ellipsized away
    // next to the league label. Gated by hideScores so spoiler mode stays
    // clean.
    final possessionId = live ? g.situation?.possessionTeamId : null;
    final liveProgress = live && !widget.hideScores
        ? g.situation?.text?.trim()
        : null;
    final showProgress =
        liveProgress != null && liveProgress.isNotEmpty;

    Widget teamLine(SportsTeam t, {required bool leading}) {
      final firstScore = int.tryParse(g.first.score ?? '');
      final secondScore = int.tryParse(g.second.score ?? '');
      final mine = int.tryParse(t.score ?? '');
      final other = identical(t, g.first) ? secondScore : firstScore;
      final winning = g.state == GameState.post &&
          (t.score == 'W' || (mine != null && other != null && mine > other));
      return Row(
        children: [
          SizedBox(
            width: 16,
            child: leading
                ? const SizedBox()
                : Text(g.joiner,
                    style: TextStyle(
                        fontSize: 10,
                        color: interfaceColor(context, Colors.white54))),
          ),
          SportsLogo(
              url: t.logoUrl,
              size: dense
                  ? (g.league.kind == SportsKind.tennis ? 16 : 18)
                  : widget.compact
                      ? (g.league.kind == SportsKind.tennis ? 18 : 20)
                      : 26,
              fallback: t.abbreviation,
              color: t.color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                t.rankLabel.isEmpty
                    ? t.shortName
                    : '${t.rankLabel} ${t.shortName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: dense
                        ? 13
                        : widget.compact
                            ? 14
                            : 16,
                    fontWeight: FontWeight.w700,
                    color: g.state == GameState.post && !winning
                        ? interfaceColor(context, Colors.white70)
                        : interfaceColor(context, Colors.white))),
          ),
          if (showScore && possessionId != null && possessionId == t.id)
            Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(Icons.circle,
                    size: 7, color: scheme.primary)),
          if (showScore)
            Text(t.score ?? '',
                style: TextStyle(
                    fontSize: dense
                        ? 16
                        : widget.compact
                            ? (g.league.kind == SportsKind.tennis ? 16 : 18)
                            : 20,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: winning || live
                        ? interfaceColor(context, Colors.white)
                        : interfaceColor(context, Colors.white70)))
          else if (t.record != null)
            Text(t.record!,
                style: TextStyle(
                    fontSize: 11,
                    color: interfaceColor(context, Colors.white54))),
        ],
      );
    }

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(
              MediaQuery.textScalerOf(context).scale(1) * widget.scale)),
      child: Padding(
      padding:
          EdgeInsets.only(right: widget.fillWidth ? 0 : 12, top: 2, bottom: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Remote OK: short = watch, hold = channel menu (key path). Mouse/touch
          // long-press opens the menu too; a plain click keeps InkWell's onTap.
          HoldToActivate(
            onTap: widget.onTap,
            onHold: widget.onHold,
            child: InkWell(
              focusNode: widget.focusNode,
              borderRadius: BorderRadius.circular(tokens.rowRadius),
              onTap: () {
                widget.focusNode.requestFocus();
                widget.onTap();
              },
              onFocusChange: (f) {
                setState(() => _focused = f);
                if (f) widget.onFocus();
              },
              child: AnimatedScale(
                scale: 1.0,
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                child: Container(
                  width: widget.fillWidth
                      ? double.infinity
                      : (dense
                              ? _GameCard.landscapeWidth
                              : widget.compact
                                  ? _GameCard.compactWidth
                                  : _GameCard.width) *
                          widget.scale,
                  height: (dense
                          ? _GameCard.landscapeHeight
                          : widget.compact
                              ? _GameCard.compactHeight
                              : _GameCard.height) *
                      widget.scale,
                  // A thicker focus outline must not squeeze/reflow the text.
                  padding: EdgeInsets.symmetric(
                      horizontal: (dense
                              ? 7
                              : widget.compact
                                  ? 8
                                  : 10) -
                          frameInset,
                      vertical: (dense
                              ? (g.league.kind == SportsKind.tennis ? 2 : 4)
                              : widget.compact
                                  ? (g.league.kind == SportsKind.tennis ? 2 : 5)
                                  : 6) -
                          frameInset),
                  decoration: BoxDecoration(
                    // Watching: a light gold tint + thin frame (the
                    // "WATCHING" pill is the main cue; a thick frame read
                    // like the focused card).
                    color: _focused
                        ? null
                        : widget.previewing
                            ? scheme.primary.withValues(alpha: 0.14)
                            : interfaceColor(context, Colors.white)
                                .withValues(alpha: 0.07),
                    gradient: _focused ? sportsFocusSheen(scheme) : null,
                    borderRadius: BorderRadius.circular(tokens.rowRadius),
                    border: Border.all(
                        color: _focused
                            ? scheme.primary
                            : widget.previewing
                                ? scheme.primary.withValues(alpha: 0.6)
                                : interfaceColor(context, Colors.white10),
                        width: frameWidth),
                    boxShadow: _focused && tokens.focusGlowBlur > 0
                        ? [
                            BoxShadow(
                                color: scheme.primary.withValues(
                                    alpha: tokens.focusGlowAlpha),
                                blurRadius: tokens.focusGlowBlur)
                          ]
                        : const [],
                  ),
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(height: 1.2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            // A guide channel has no team logos to show, so its
                            // own mark stands in (RedZone).
                            if (g.league.kind == SportsKind.broadcast &&
                                g.league.logoUrl.isNotEmpty)
                              Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: SportsLogo(
                                      url: g.league.logoUrl,
                                      size: 14,
                                      fallback: g.league.shortName)),
                            if (widget.starred)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Icon(Icons.star,
                                    size: 13, color: scheme.primary),
                              ),
                            Expanded(
                                flex: 2,
                                child: Text(
                                    (g.league.kind == SportsKind.tennis
                                            ? '${g.league.shortName} · ${g.event?.session ?? 'Singles'}'
                                            : isFormulaOne(g)
                                                ? 'F1 · ${g.event?.session ?? 'Session'}'
                                                : '${g.league.shortName} · ${leagueDescription(g.league)}')
                                        .toUpperCase(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 11,
                                        letterSpacing: .8,
                                        fontWeight: FontWeight.w700,
                                        color: interfaceColor(
                                            context, Colors.white60)))),
                            const SizedBox(width: 5),
                            if (widget.previewing)
                              Icon(Icons.equalizer,
                                  size: 13, color: scheme.primary),
                            // Takes the rest of the row (status right-aligned)
                            // and shrinks a long status next to the pill.
                            Expanded(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (live &&
                                      (g.isScheduleOnly || g.isOnAirOnly))
                                    Padding(
                                        padding:
                                            const EdgeInsets.only(right: 4),
                                        child: Icon(Icons.schedule,
                                            size: 12,
                                            color: interfaceColor(context,
                                                const Color(0xFFE2C18C)))),
                                  if (live &&
                                      !g.isScheduleOnly &&
                                      !g.isOnAirOnly)
                                    Container(
                                      width: 7,
                                      height: 7,
                                      margin: const EdgeInsets.only(right: 5),
                                      decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: interfaceColor(
                                              context, Colors.redAccent)),
                                    ),
                                  Flexible(
                                    child: Text(status,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: live
                                                ? (g.isScheduleOnly ||
                                                        g.isOnAirOnly)
                                                    ? interfaceColor(context,
                                                        const Color(0xFFE2C18C))
                                                    : interfaceColor(context,
                                                        Colors.redAccent)
                                                : interfaceColor(
                                                    context, Colors.white))),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (showProgress)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(liveProgress,
                                key: ValueKey(
                                    'game-progress-${widget.game.id}'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: interfaceColor(
                                        context, Colors.white)))),
                        if (g.league.kind == SportsKind.tennis &&
                            g.event != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Tooltip(
                              message: [
                                g.event!.title,
                                g.event?.session,
                                g.event?.court
                              ]
                                  .whereType<String>()
                                  .where((s) => s.isNotEmpty)
                                  .join(' · '),
                              child: Text(g.event!.title,
                                  key: ValueKey('tennis-tournament-${g.id}'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: interfaceColor(
                                          context, Colors.white))),
                            ),
                          ),
                        SizedBox(
                            height: dense || g.league.kind == SportsKind.tennis
                                ? 1
                                : 3),
                        if (g.league.isField)
                          _EventCardBody(
                              game: g,
                              hideScores: widget.hideScores,
                              compact: widget.compact)
                        else ...[
                          teamLine(g.first, leading: true),
                          SizedBox(
                              height:
                                  dense || g.league.kind == SportsKind.tennis
                                      ? 1
                                      : 2),
                          teamLine(g.second, leading: false),
                        ],
                        if (oddsLine != null)
                          Text(oddsLine,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: dense ? 9.5 : 10,
                                  height: 1.1,
                                  letterSpacing: .3,
                                  fontWeight: FontWeight.w600,
                                  color: interfaceColor(
                                      context, Colors.white60))),
                        const Spacer(),
                        Divider(
                            height: 4,
                            thickness: .5,
                            color: scheme.onSurface.withValues(alpha: .09)),
                        Row(
                          children: [
                            Icon(
                                widget.chooseFeed
                                    ? Icons.help_outline
                                    : widget.match != null
                                        ? (widget.match!.isConfident
                                            ? Icons.live_tv
                                            : Icons.help_outline)
                                        : widget.matching
                                            ? Icons.search
                                            : Icons.add_circle_outline,
                                size: 13,
                                color: channelColor),
                            const SizedBox(width: 5),
                            Expanded(
                              child: widget.match == null && widget.matching
                                  ? SportsEventMatchStatus(
                                      stage: widget.matchStage,
                                      error: widget.matchError,
                                      hasCandidates:
                                          widget.hasCheckedCandidates,
                                      color: channelColor)
                                  : Text(
                                      widget.chooseFeed
                                          ? tr('Two feeds · Choose')
                                          // A mapped team channel says so: a
                                          // mapping must never look like an
                                          // unexplained automatic choice.
                                          : widget.match == null
                                              ? 'No channel · Choose'
                                              : widget.match!.reason ==
                                                      MatchReason.teamFeed
                                                  ? '${tr('Team channel')} · ${widget.match!.channel.name}'
                                                  : widget.match!.isConfident
                                                      ? 'Watch · ${widget.match!.channel.name}'
                                                      : 'Possible · ${widget.match!.channel.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: !widget.chooseFeed &&
                                                  widget.match?.isConfident ==
                                                      true
                                              ? scheme.onSurface
                                                  .withValues(alpha: .8)
                                              : channelColor)),
                            ),
                          ],
                        ),
                        if (widget.match != null && !widget.chooseFeed)
                          Padding(
                              padding: const EdgeInsets.only(left: 18, top: 1),
                              child: ChannelNowLabel(
                                  channel: widget.match!.channel,
                                  redundantTitle:
                                      g.isGuideEvent ? g.title : null,
                                  fontSize: dense
                                      ? 9.5
                                      : widget.compact
                                          ? 10
                                          : 10.5)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

// =================================================================== dialogs

/// Both teams mapped to their own feed: the viewer says which one, once.
class _FeedChoiceDialog extends StatelessWidget {
  const _FeedChoiceDialog({required this.game, required this.feeds});
  final SportsGame game;
  final ({Channel home, Channel away}) feeds;

  @override
  Widget build(BuildContext context) {
    Widget choice(
            {required Key key,
            required SportsTeam team,
            required Channel channel,
            bool autofocus = false,
            required VoidCallback onTap}) =>
        ListTile(
            key: key,
            autofocus: autofocus,
            dense: true,
            minTileHeight: 48,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: SportsLogo(
                url: team.logoUrl,
                size: 24,
                fallback: team.abbreviation,
                color: team.color),
            onTap: onTap,
            title: Text(team.name,
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
            subtitle:
                Text(channel.name, style: const TextStyle(fontSize: 10.5)));
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      scrollable: true,
      title: Text(tr('Which feed?'),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Both teams have their own channel'),
              style: TextStyle(
                  color: interfaceColor(context, Colors.white70),
                  fontSize: 12)),
          const SizedBox(height: 6),
          choice(
            key: const ValueKey('feed-choice-home'),
            autofocus: true,
            team: game.home,
            channel: feeds.home,
            onTap: () => Navigator.of(context).pop(feeds.home),
          ),
          choice(
            key: const ValueKey('feed-choice-away'),
            team: game.away,
            channel: feeds.away,
            onTap: () => Navigator.of(context).pop(feeds.away),
          ),
        ]),
      ),
    );
  }
}

enum _PickScope { game, first, second }

class _PickScopeDialog extends StatelessWidget {
  const _PickScopeDialog({required this.game, required this.channel});
  final SportsGame game;
  final Channel channel;

  @override
  Widget build(BuildContext context) {
    Widget choice(
            {bool autofocus = false,
            IconData? icon,
            Widget? leading,
            required String title,
            String? subtitle,
            required VoidCallback onTap}) =>
        ListTile(
            autofocus: autofocus,
            dense: true,
            minTileHeight: 48,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: leading ?? Icon(icon, size: 18),
            onTap: onTap,
            title: Text(title,
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
            subtitle: subtitle == null
                ? null
                : Text(subtitle, style: const TextStyle(fontSize: 10.5)));
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      scrollable: true,
      title: Text(tr('Remember this channel?'),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(channel.name,
                style: TextStyle(
                    color: interfaceColor(context, Colors.white70),
                    fontSize: 12)),
            const SizedBox(height: 6),
            choice(
              autofocus: true,
              icon: Icons.event,
              title: tr('Just this game'),
              subtitle: tr('Best for channels named after one game'),
              onTap: () => Navigator.of(context).pop(_PickScope.game),
            ),
            // Event sports: one "always" choice for the whole series (Sky
            // Sports F1, Golf Channel) — remembering a channel per golfer or
            // fighter would never come up again.
            if (game.league.kind != SportsKind.team)
              choice(
                leading: SportsLogo(
                    url: game.league.logoUrl,
                    size: 24,
                    fallback: game.league.shortName),
                title: tr('Always for {name}', {'name': game.league.name}),
                subtitle:
                    tr('Best for a channel that carries the whole series'),
                onTap: () => Navigator.of(context).pop(_PickScope.first),
              )
            else
              for (final (scope, team) in [
                (_PickScope.first, game.first),
                (_PickScope.second, game.second),
              ])
                choice(
                  leading: SportsLogo(
                      url: team.logoUrl,
                      size: 24,
                      fallback: team.abbreviation,
                      color: team.color),
                  title: tr('Always for the {shortName}',
                      {'shortName': team.shortName}),
                  subtitle:
                      tr('Best for a regular channel, like a regional network'),
                  onTap: () => Navigator.of(context).pop(scope),
                ),
          ],
        ),
      ),
    );
  }
}
