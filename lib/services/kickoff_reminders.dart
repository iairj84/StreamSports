import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../models/channel.dart';
import '../models/sports.dart';
import '../utils/sports_automatic_scope.dart';
import '../utils/sports_channel_filter.dart';
import 'epg_service.dart';
import 'playlist_manager.dart';
import 'sports_channel_matcher.dart';
import 'sports_follows.dart';
import 'sports_service.dart';
import 'storage_service.dart';

/// One upcoming game involving a followed team, plus the channel a Watch
/// press would start when matching already knows one.
class KickoffReminder {
  const KickoffReminder({required this.game, required this.channel});

  final SportsGame game;
  final Channel? channel;

  /// Stable identity for this reminder (fixture and its start time).
  String get key => KickoffReminders.keyOf(game);
}

/// In-app kickoff banner state for followed teams.
///
/// Scope is deliberately narrow: no notification permission, no background
/// job, no new package. While the app is up it checks the followed leagues
/// for games that start in the next ten minutes, shows the earliest one in
/// [KickoffBanner], and remembers dismissals for the session. It never tunes
/// by itself; on touch devices the banner's Watch button opens the matched
/// channel, and on TV the banner stays passive so it cannot take remote focus
/// or arrow keys from what the viewer is doing.
class KickoffReminders extends ChangeNotifier {
  KickoffReminders({
    DateTime Function()? clock,
    Duration interval = const Duration(seconds: 30),
    Future<List<SportsGame>> Function(List<SportsLeague>, DateTime)? loadDay,
    Future<Channel?> Function(SportsGame)? findChannel,
  })  : _clock = clock ?? DateTime.now,
        _interval = interval,
        _loadDay = loadDay,
        _findChannel = findChannel;

  static final KickoffReminders instance = KickoffReminders();

  /// How early before kick-off the banner appears.
  static const leadTime = Duration(minutes: 10);

  /// Upper bound on channel matching so a slow matcher cannot hold the
  /// reminder itself back; the next poll retries an unresolved channel.
  static const channelTimeout = Duration(seconds: 15);

  static final _inactiveStatus =
      RegExp(r'postponed|cancelled|canceled', caseSensitive: false);

  final DateTime Function() _clock;
  final Duration _interval;
  final Future<List<SportsGame>> Function(List<SportsLeague>, DateTime)?
      _loadDay;
  final Future<Channel?> Function(SportsGame)? _findChannel;

  StorageService? _storage;
  PlaylistManager? _playlist;
  EpgService? _epg;
  Timer? _timer;
  Future<void>? _inFlight;
  bool _refreshAgain = false;
  int _generation = 0;

  final Map<String, DateTime> _dismissed = {};
  final Map<String, Channel> _channels = {};
  List<KickoffReminder> _active = const [];

  /// Reminders in time order, earliest kick-off first.
  List<KickoffReminder> get active => _active;

  /// Identity of one fixture including its start time, so a rescheduled game
  /// does not inherit an earlier dismissal.
  static String keyOf(SportsGame game) =>
      '${SportsChannelPicks.eventKey(game)}@${game.start.millisecondsSinceEpoch}';

  /// Starts the poll timer and loads once. Safe to call again; the previous
  /// session's timers, dismissals and cached matches are dropped.
  void start({
    required StorageService storage,
    required PlaylistManager playlist,
    required EpgService epg,
  }) {
    _timer?.cancel();
    _generation++;
    _storage = storage;
    _playlist = playlist;
    _epg = epg;
    _inFlight = null;
    _refreshAgain = false;
    _dismissed.clear();
    _channels.clear();
    _active = const [];
    _timer = Timer.periodic(_interval, (_) => _tick());
    unawaited(refresh());
  }

  /// Stops polling and clears the banner. Called on teardown and retry.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _storage = null;
    _playlist = null;
    _epg = null;
    _inFlight = null;
    _refreshAgain = false;
    _dismissed.clear();
    _channels.clear();
    _active = const [];
  }

  /// Checks now instead of waiting for the next poll. Used after settings
  /// change or the app returns to the foreground.
  void refreshNow() {
    unawaited(refresh());
  }

  void _tick() {
    if (_storage == null) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    unawaited(refresh());
  }

  /// Runs one check. Concurrent callers join the running check and request
  /// one more pass after it finishes, so a settings flip is never lost.
  Future<void> refresh({DateTime? now, StorageService? storage}) {
    final pending = _inFlight;
    if (pending != null) {
      _refreshAgain = true;
      return pending;
    }
    final future = _refreshLoop(now: now, storage: storage);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
  }

  Future<void> _refreshLoop({DateTime? now, StorageService? storage}) async {
    final generation = _generation;
    do {
      _refreshAgain = false;
      await _refreshOnce(now: now, storage: storage, generation: generation);
    } while (_refreshAgain && generation == _generation);
  }

  Future<void> _refreshOnce({
    DateTime? now,
    StorageService? storage,
    required int generation,
  }) async {
    if (generation != _generation) return;
    final source = storage ?? _storage;
    if (source == null) return;
    if (!_isEnabled(source)) {
      _publish(const []);
      return;
    }
    var follows = SportsFollows.load(source);
    if (follows.teams.isEmpty) {
      _publish(const []);
      return;
    }
    final leagues = <String, SportsLeague>{
      for (final team in follows.teams)
        if (sportsLeagueById(team.leagueId) case final league?) league.id: league,
    }.values.toList();
    if (leagues.isEmpty) {
      _publish(const []);
      return;
    }
    final at = now ?? _clock();
    final today = DateTime(at.year, at.month, at.day);
    final edge = at.add(leadTime);
    final lastDay = DateTime(edge.year, edge.month, edge.day);
    final days = <DateTime>[today, if (lastDay != today) lastDay];
    List<List<SportsGame>> loaded;
    try {
      loaded = await Future.wait([
        for (final day in days) _gamesFor(source, leagues, day),
      ]);
    } catch (error) {
      debugPrint('Kickoff reminders: score load failed (${error.runtimeType})');
      return;
    }
    if (generation != _generation) return;
    if (!_isEnabled(source)) {
      _publish(const []);
      return;
    }
    // Re-read follows after the network wait so a team unfollowed meanwhile
    // stops reminding at once.
    follows = SportsFollows.load(source);
    final games = dedupeSportsEvents(loaded.expand((games) => games));
    _dismissed.removeWhere(
        (_, start) => start.isBefore(at.subtract(const Duration(hours: 2))));
    final upcoming = selectUpcoming(games,
        now: at,
        involves: follows.involves,
        dismissed: _dismissed.keys.toSet());
    final upcomingKeys = {for (final game in upcoming) keyOf(game)};
    _channels.removeWhere((key, _) => !upcomingKeys.contains(key));
    // Re-read dismissals at publication time: the viewer can close the banner
    // while a later channel lookup is in flight, and it must not come back.
    List<KickoffReminder> snapshot() => [
          for (final game in upcoming)
            if (!_dismissed.containsKey(keyOf(game)))
              KickoffReminder(game: game, channel: _channels[keyOf(game)]),
        ];
    for (final game in upcoming) {
      final key = keyOf(game);
      if (_channels.containsKey(key)) continue;
      Channel? channel;
      try {
        channel = await _resolveChannel(game, source).timeout(channelTimeout);
      } catch (error) {
        // Leave the key uncached so the next poll retries the lookup. The
        // reminder still shows without a Watch action.
        debugPrint(
            'Kickoff reminders: channel lookup failed (${error.runtimeType})');
        continue;
      }
      if (generation != _generation) return;
      if (!_isEnabled(source)) {
        _publish(const []);
        return;
      }
      // A null answer is not cached: coverage can appear after the guide or
      // matcher finishes loading, and the next poll should pick it up. Publish
      // only after the lookup attempt so the 15 s banner timer does not run
      // while Watch is still being resolved.
      if (channel != null) _channels[key] = channel;
    }
    if (generation != _generation) return;
    if (!_isEnabled(source)) {
      _publish(const []);
      return;
    }
    _publish(snapshot());
  }

  Future<List<SportsGame>> _gamesFor(
      StorageService storage, List<SportsLeague> leagues, DateTime day) {
    final loader = _loadDay;
    if (loader != null) return loader(leagues, day);
    return SportsService.instance.gamesForDay(leagues, day);
  }

  Future<Channel?> _resolveChannel(
      SportsGame game, StorageService storage) async {
    final injected = _findChannel;
    if (injected != null) return injected(game);
    final playlist = _playlist;
    final epg = _epg;
    if (playlist == null || epg == null) return null;
    final matcher = SportsChannelMatcher.shared(epg);
    await playlist.ensureLiveChannelsLoaded();
    await matcher.prepare(SportsChannelMatcher.matchChannels(playlist,
        preferredId: storage.getSportsPreferredPlaylistId()));
    final matches = automaticSportsMatches(
        await matcher.matchDay([game], SportsChannelPicks.load(storage)),
        playlist);
    final rows = matches[SportsChannelPicks.eventKey(game)];
    if (rows == null || rows.isEmpty) return null;
    return (preferredPlaybackChannel(rows, SportsChannelFilter.all) ??
            rows.first)
        .channel;
  }

  bool _isEnabled(StorageService storage) =>
      !storage.getHideSports() && storage.getSportsKickoffReminders();

  /// Marks [reminder] as seen for this session. The next followed game, if
  /// any, moves up to the banner.
  void dismiss(KickoffReminder reminder) {
    _dismissed[reminder.key] = reminder.game.start;
    final next = [
      for (final current in _active)
        if (current.key != reminder.key) current,
    ];
    if (next.length == _active.length) return;
    _active = List.unmodifiable(next);
    notifyListeners();
  }

  void _publish(List<KickoffReminder> next) {
    if (_sameReminders(_active, next)) return;
    _active = List.unmodifiable(next);
    notifyListeners();
  }

  static bool _sameReminders(
      List<KickoffReminder> a, List<KickoffReminder> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].game.title != b[i].game.title ||
          a[i].channel?.id != b[i].channel?.id) {
        return false;
      }
    }
    return true;
  }

  /// Games worth a banner at [now]: upcoming, not postponed or cancelled,
  /// involving a followed participant, inside [lead] and not dismissed.
  /// Deduplicated and sorted by kick-off time.
  @visibleForTesting
  static List<SportsGame> selectUpcoming(
    Iterable<SportsGame> games, {
    required DateTime now,
    required bool Function(SportsGame) involves,
    Set<String> dismissed = const {},
    Duration lead = leadTime,
  }) {
    final end = now.add(lead);
    final result = <SportsGame>[];
    for (final game in dedupeSportsEvents(games)) {
      if (game.state != GameState.pre) continue;
      if (_inactiveStatus.hasMatch(game.statusText)) continue;
      if (!involves(game)) continue;
      if (dismissed.contains(keyOf(game))) continue;
      final start = game.start;
      if (!start.isAfter(now) || start.isAfter(end)) continue;
      result.add(game);
    }
    result.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      final byTitle = a.title.compareTo(b.title);
      if (byTitle != 0) return byTitle;
      return SportsChannelPicks.eventKey(a)
          .compareTo(SportsChannelPicks.eventKey(b));
    });
    return result;
  }
}
