import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/sports.dart';
import '../models/surface_style.dart';
import '../services/app_preferences.dart';
import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';
import '../services/sports_follows.dart';
import '../services/sports_service.dart';
import '../services/storage_service.dart';
import '../utils/interface_colors.dart';
import '../utils/sports_fixture_presentation.dart';
import '../utils/sports_team_feeds.dart';
import '../utils/time_format.dart';
import 'sports_filter_picker.dart';
import '../utils/tv_theme.dart';

/// Scores while watching.
///
/// Loads the day's fixtures the viewer already follows, keeps them in one row
/// of cards — live, then starting soon, then finals — and scopes the row to
/// what is live now by default. Left/Right walks the games, Up/Down changes the
/// scope (Live, All, then each sport), OK hands the game back to the player so
/// it can tune the matched channel.
class PlayerScoresPanel extends StatefulWidget {
  const PlayerScoresPanel(
      {super.key,
      this.focusNode,
      required this.onClose,
      required this.onPlay,
      this.watchingGame,
      this.watchedChannel,
      this.onSwapFeed,
      this.scores});

  /// Injected for tests; production uses the shared singleton.
  final SportsService? scores;

  /// The player owns this node so it can hand the remote over on open and take
  /// it back on close.
  final FocusNode? focusNode;
  final VoidCallback onClose;
  final ValueChanged<SportsGame> onPlay;

  /// The game currently playing, when the viewer tuned it from this app. The
  /// row opens on that card instead of the first one.
  final SportsGame? watchingGame;

  /// The channel that game is playing now, when the host knows it: the feeds
  /// row marks the one on screen.
  final Channel? watchedChannel;

  /// Switch the watched game to its other mapped feed. Null where the host
  /// cannot retune; the row then only reports which feed is on.
  final ValueChanged<Channel>? onSwapFeed;

  @override
  State<PlayerScoresPanel> createState() => _PlayerScoresPanelState();
}

/// One choice in the Up/Down cycle: the live-only row, everything, or a sport.
class _Scope {
  const _Scope(this.label, this.sport,
      {required this.liveOnly, this.involves});

  final String label;
  final String? sport;
  final bool liveOnly;

  /// Set on the My Teams scope: only games involving a followed team pass.
  final bool Function(SportsGame)? involves;

  bool accepts(SportsGame game) =>
      (!liveOnly || game.isLive) &&
      (sport == null || _sportOf(game) == sport) &&
      (involves == null || involves!(game));

  String get id {
    if (involves != null) return 'my-teams';
    if (liveOnly) return 'live';
    if (sport != null) return 'sport:$sport';
    return 'all';
  }

  static String _sportOf(SportsGame game) => game.league.espnPath.split('/').first;
}

class _PlayerScoresPanelState extends State<PlayerScoresPanel> {
  static const _cardExtent = 218.0;
  final _cards = <FocusNode>[];
  final _scroll = ScrollController();
  List<SportsGame> _games = const [];
  SportsFollows? _follows;
  bool _hideScores = false;
  bool _hideMyTeamsScores = false;
  int _scope = 1;
  int _index = 0;
  bool _loading = true;
  String? _error;

  /// Both mapped feeds of the game being watched, when it has two.
  ({Channel home, Channel away})? _watchedFeeds;

  @override
  void initState() {
    super.initState();
    SportsService.preferencesRevision.addListener(_onHouseholdSportsChanged);
    _load();
  }

  void _onHouseholdSportsChanged() {
    if (mounted) _load();
  }

  @override
  void dispose() {
    SportsService.preferencesRevision
        .removeListener(_onHouseholdSportsChanged);
    for (final node in _cards) {
      node.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  /// RedZone's own card on Sundays, when the playlist carries a channel for
  /// it: the channel is the card, so it sits with the live games.
  SportsGame? _redZoneCard(List<SportsLeague> leagues, DateTime now) {
    if (now.weekday != DateTime.sunday) return null;
    if (!leagues.any((l) => l.id == 'nfl')) return null;
    final channel = redZoneChannelOf(
        context.read<PlaylistManager>().visibleLiveChannels,
        SportsChannelPicks.load(context.read<StorageService>())
            .redZoneChannelId);
    return channel == null
        ? null
        : nflRedZoneGame(now, logoUrl: channel.logoUrl);
  }

  bool _hideFor(SportsGame game) => sportsShouldHideScore(
        game,
        hideAll: _hideScores,
        hideMyTeams: _hideMyTeamsScores,
        involves: _follows?.involves ?? (_) => false,
      );

  /// The two feeds of the game on screen, or null when it has one, none, or a
  /// saved game pick that answers it already.
  ({Channel home, Channel away})? _resolveWatchedFeeds(StorageService storage) {
    final watched = widget.watchingGame;
    if (watched == null) return null;
    final picks = SportsChannelPicks.load(storage);
    if (picks.gamePickFor(watched) != null) return null;
    return mappedTeamFeeds(watched, picks, context.read<PlaylistManager>());
  }

  /// The feed to switch to when [game] is the one being watched, or null when
  /// there is nothing to swap: another game, one mapped side, or a channel that
  /// is neither feed.
  Channel? _swapTargetFor(SportsGame? game) {
    final feeds = _watchedFeeds;
    final watched = widget.watchingGame;
    if (feeds == null || watched == null || game == null) return null;
    if (game.id != watched.id ||
        game.league.espnPath != watched.league.espnPath) {
      return null;
    }
    final playing = widget.watchedChannel?.id;
    if (playing == feeds.home.id) return feeds.away;
    if (playing == feeds.away.id) return feeds.home;
    return null;
  }

  /// OK on a game tunes it; on the game already on screen it swaps to the other
  /// mapped feed, which is what the feeds row under the cards advertises.
  void _activate(SportsGame game) {
    final swap = _swapTargetFor(game);
    final onSwap = widget.onSwapFeed;
    if (swap != null && onSwap != null) {
      onSwap(swap);
      return;
    }
    widget.onPlay(game);
  }

  Future<void> _load() async {
    final storage = context.read<StorageService>();
    _watchedFeeds = _resolveWatchedFeeds(storage);
    _follows = SportsFollows.load(storage);
    _hideScores = storage.getSportsHideScores();
    _hideMyTeamsScores = storage.getSportsHideMyTeamsScores();
    final remembered = storage.getSportsScoresScope();
    final leagues = [
      for (final id in storage.getSportsLeagues() ?? const <String>[])
        sportsLeagueById(id)
    ].whereType<SportsLeague>().toList();
    if (leagues.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final now = DateTime.now();
      // A conference and its Top 25 poll publish the same scoreboard row: one
      // game, one card, even though the leagues are both selected.
      final games = dedupeSportsEvents(await (widget.scores ??
              SportsService.instance)
          .gamesForDay(leagues, now));
      if (!mounted) return;
      final redZone = _redZoneCard(leagues, now);
      // Finals stay: they are the end of the running order, not noise.
      final ordered = [
        if (redZone != null) redZone,
        ...games,
      ]
        ..sort((a, b) {
          int bucket(SportsGame g) => g.isLive
              ? 0
              : g.state == GameState.post
                  ? 2
                  : 1;
          final byBucket = bucket(a).compareTo(bucket(b));
          if (byBucket != 0) return byBucket;
          return bucket(a) == 2
              ? b.start.compareTo(a.start)
              : a.start.compareTo(b.start);
        });
      setState(() {
        _games = ordered;
        _loading = false;
        // Land on Live when there is something live to watch, then on the game
        // the viewer is already watching. A remembered scope wins when it
        // still exists and still has games; watching-game landing overrides.
        _scope = ordered.any((g) => g.isLive) ? 0 : 1;
        if (remembered != null) {
          final scopes = _scopes;
          final match = scopes.indexWhere((s) =>
              s.id == remembered && ordered.any(s.accepts));
          if (match >= 0) _scope = match;
        }
        _index = 0;
        _landOnWatched();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusCard(_index, _visible);
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Scores could not be loaded.';
        });
      }
    }
  }

  List<_Scope> get _scopes {    final seen = <String>{};
    for (final game in _games) {
      seen.add(_Scope._sportOf(game));
    }
    final sports = seen.toList()
      ..sort((a, b) => sportLabel(a).compareTo(sportLabel(b)));
    return [
      const _Scope('LIVE', null, liveOnly: true),
      const _Scope('All', null, liveOnly: false),
      // No followed teams, no scope: the Up/Down cycle skips empty scopes,
      // so hiding it keeps the cycle tight instead of landing on blank rows.
      if (_follows case final SportsFollows follows
          when follows.teams.isNotEmpty)
        _Scope('My Teams', null, liveOnly: false, involves: follows.involves),
      for (final sport in sports)
        _Scope(shortSportLabel(sport), sport, liveOnly: false),
    ];
  }

  _Scope get _current {
    final scopes = _scopes;
    return scopes[_scope.clamp(0, scopes.length - 1)];
  }

  /// Opening while watching a game should land on that game's card: the viewer
  /// already picked it, so walking the row back to it is noise. A class stands
  /// for a league, so a season-level stand-in can still find the same fixture.
  void _landOnWatched() {
    final watched = widget.watchingGame;
    if (watched == null) return;
    bool isWatched(SportsGame game) =>
        game.id == watched.id &&
        game.league.espnPath == watched.league.espnPath;
    if (!_games.any(isWatched)) return;
    final scope =
        _scopes.indexWhere((s) => _games.any((g) => isWatched(g) && s.accepts(g)));
    if (scope < 0) return;
    _scope = scope;
    final index = _visible.indexWhere(isWatched);
    if (index >= 0) _index = index;
  }

  List<SportsGame> get _visible {
    final scope = _current;
    return _games.where(scope.accepts).toList();
  }

  void _focusCard(int index, List<SportsGame> games) {
    if (games.isEmpty) return;
    final next = index.clamp(0, games.length - 1);
    setState(() => _index = next);
    while (_cards.length <= next) {
      _cards.add(FocusNode(debugLabel: 'scores-card-${_cards.length}'));
    }
    _cards[next].requestFocus();
    if (_scroll.hasClients) {
      final target = (next * _cardExtent) - 40;
      _scroll.animateTo(target.clamp(0, _scroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 140), curve: Curves.easeOut);
    }
  }

  void _changeScope(int delta) {
    final count = _scopes.length;
    var next = _scope;
    for (var step = 0; step < count; step++) {
      next = (next + delta) % count;
      if (next < 0) next += count;
      final scope = _scopes[next];
      if (_games.any(scope.accepts)) break;
    }
    setState(() {
      _scope = next;
      _index = 0;
    });
    unawaited(context
        .read<StorageService>()
        .setSportsScoresScope(_scopes[next].id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusCard(0, _visible);
    });
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final games = _visible;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      _focusCard(_index + 1, games);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _focusCard(_index - 1, games);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      if (_scopes.length < 2) return KeyEventResult.ignored;
      _changeScope(key == LogicalKeyboardKey.arrowDown ? 1 : -1);
      return KeyEventResult.handled;
    }
    if ([LogicalKeyboardKey.select, LogicalKeyboardKey.enter].contains(key)) {
      if (_index < games.length) _activate(games[_index]);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _status(SportsGame game) {
    if (_hideFor(game)) {
      if (game.isLive) return 'LIVE';
      if (game.state == GameState.post) return 'Final';
      return TimeFormat.hm.format(game.start.toLocal());
    }
    if (game.isLive) {
      // Clock plus who has the ball: "3rd 04:12 · 2nd & 7 at NE 32".
      final progress = sportsLiveProgress(game);
      return progress.isEmpty ? 'LIVE' : progress;
    }
    if (game.state == GameState.post) {
      return game.statusText.isEmpty ? 'Final' : game.statusText;
    }
    return TimeFormat.hm.format(game.start.toLocal());
  }

  Widget _teamRow(SportsGame game, SportsTeam side) {
    final label =
        side.abbreviation.isEmpty ? side.shortName : side.abbreviation;
    final rank = side.rankLabel;
    final possessionId =
        game.isLive ? game.situation?.possessionTeamId : null;
    final hasBall =
        possessionId != null && possessionId == side.id;
    // Before kick-off a 0-0 is noise: the records are the useful line.
    // Hidden My Teams games show the record instead of the score so the
    // spoiler cannot leak through the panel or the sport rows.
    final trailing = game.state == GameState.pre || _hideFor(game)
        ? (side.record ?? '')
        : (side.score ?? '');
    return Row(children: [
      Expanded(
          child: Text(rank.isEmpty ? label : '$rank $label',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: interfaceColor(context, Colors.white)))),
      if (hasBall)
        ExcludeSemantics(
            child: Tooltip(
                message: 'Possession',
                child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(Icons.circle,
                        size: 7,
                        color: Theme.of(context).colorScheme.primary)))),
      const SizedBox(width: 4),
      Text(trailing,
          style: TextStyle(
              fontSize: game.state == GameState.pre ? 10.5 : 12.5,
              fontWeight: game.state == GameState.pre
                  ? FontWeight.w400
                  : FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: interfaceColor(
                  context, game.state == GameState.pre ? Colors.white54 : Colors.white70))),
    ]);
  }

  Widget _card(SportsGame game, int index) {
    final muted = interfaceColor(context, Colors.white54);
    final tokens = SurfaceTokens.forStyle(
        context.watch<AppPreferences?>()?.surfaceStyle ??
            SurfaceStyle.classic);
    final focused = index < _cards.length && _cards[index].hasFocus;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        focusNode: _cards[index],
        borderRadius: BorderRadius.circular(
            tokens.isModern ? tokens.blockRadius : 4),
        onTap: () => _activate(game),
        onFocusChange: (hasFocus) {
          if (hasFocus) setState(() => _index = index);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: interfaceColor(context, Colors.white).withValues(alpha: .06),
            borderRadius: BorderRadius.circular(
                tokens.isModern ? tokens.blockRadius : 4),
            border: Border.all(
                color: focused
                    ? Theme.of(context).colorScheme.primary
                    : interfaceColor(context, Colors.white10)),
            boxShadow: focused && tokens.focusGlowBlur > 0
                ? [
                    BoxShadow(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: tokens.focusGlowAlpha),
                        blurRadius: tokens.focusGlowBlur)
                  ]
                : const [],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(children: [
                // Football and basketball share league names (SEC, Big Ten), so
                // the sport icon is what tells two concurrent rows apart.
                Icon(sportIcon(_Scope._sportOf(game)), size: 11, color: muted),
                const SizedBox(width: 4),
                Expanded(
                    child: Text(game.league.shortName.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 9, letterSpacing: .6, color: muted))),
                Text(_status(game),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: game.isLive
                            ? interfaceColor(context, Colors.redAccent)
                            : muted)),
              ]),
              const SizedBox(height: 4),
              for (final side in [game.first, game.second]) _teamRow(game, side),
            ],
          ),
        ),
      ),
    );
  }

  Widget _scopeChip(_Scope scope, int index, Color muted) {
    final selected = index == _scope;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(10)),
            color: selected
                ? Theme.of(context).colorScheme.primary.withValues(alpha: .22)
                : Colors.transparent),
        child: Text(scope.label,
            style: TextStyle(
                fontSize: 10.5, color: selected ? Colors.white : muted)),
      ),
    );
  }

  /// Which of the two mapped feeds is on, and that OK switches when the card
  /// for the game being watched has focus. The chips are labels, not focus
  /// targets: the remote stays on the cards, where OK already means "tune this
  /// game" and here means "switch its feed".
  Widget _feedsRow(({Channel home, Channel away}) feeds, List<SportsGame> games,
      Color muted) {
    final watched = widget.watchingGame!;
    final playing = widget.watchedChannel?.id;
    final focused = _index < games.length ? games[_index] : null;
    final canSwap = _swapTargetFor(focused) != null && widget.onSwapFeed != null;
    return Padding(
      padding: const EdgeInsets.only(top: 7, left: 2),
      child: Row(children: [
        Text(tr('Feeds'),
            style: TextStyle(
                fontSize: 9,
                letterSpacing: 1.2,
                fontWeight: FontWeight.w700,
                color: muted)),
        const SizedBox(width: 8),
        _feedChip(watched.home.shortName, feeds.home,
            on: feeds.home.id == playing, muted: muted),
        const SizedBox(width: 6),
        _feedChip(watched.away.shortName, feeds.away,
            on: feeds.away.id == playing, muted: muted),
        const Spacer(),
        if (canSwap)
          Text(tr('OK switches'),
              style:
                  TextStyle(fontSize: 9.5, color: muted.withValues(alpha: .8))),
      ]),
    );
  }

  Widget _feedChip(String name, Channel channel,
      {required bool on, required Color muted}) {
    final scheme = Theme.of(context).colorScheme;
    final chip = Container(
      key: ValueKey('feed-chip-${channel.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(10)),
          color: on ? scheme.primary.withValues(alpha: .22) : Colors.transparent,
          border: Border.all(
              color: on
                  ? scheme.primary
                  : interfaceColor(context, Colors.white24))),
      child: Text(name,
          style: TextStyle(
              fontSize: 10,
              fontWeight: on ? FontWeight.w700 : FontWeight.w400,
              color: on ? Colors.white : muted)),
    );
    // A touch or mouse viewer can pick the feed here; a remote uses OK on the
    // card, which is where the hint points.
    if (on || widget.onSwapFeed == null) return chip;
    return GestureDetector(
        onTap: () => widget.onSwapFeed!(channel), child: chip);
  }

  @override
  Widget build(BuildContext context) {
    final muted = interfaceColor(context, Colors.white54);
    final tokens = SurfaceTokens.forStyle(
        context.watch<AppPreferences?>()?.surfaceStyle ??
            SurfaceStyle.classic);
    final games = _visible;
    final scopes = _scopes;
    final emptyMessage = _current.liveOnly
        ? 'Nothing live right now · Down for all today’s games.'
        : 'No games on now or next.';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onClose();
      },
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: widget.focusNode == null,
        onKeyEvent: _keys,
        child: Container(
          key: const ValueKey('player-scores-panel'),
          margin: const EdgeInsets.symmetric(horizontal: 20),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .82),
            borderRadius: BorderRadius.circular(
                tokens.isModern ? tokens.rowRadius : 6),
            border: Border.all(
                color: interfaceColor(context, Colors.white24), width: 1),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Text('SCORES',
                  style: TextStyle(
                      fontSize: 11,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w700,
                      color: muted)),
              const SizedBox(width: 12),
              for (var i = 0; i < scopes.length; i++)
                _scopeChip(scopes[i], i, muted),
              const Spacer(),
              Text(_loading ? 'Loading…' : '${games.length}',
                  style: TextStyle(fontSize: 10.5, color: muted)),
              const SizedBox(width: 10),
              Text('Back closes',
                  style: TextStyle(
                      fontSize: 10, color: muted.withValues(alpha: .8))),
            ]),
            const SizedBox(height: 8),
            if (games.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(_error ?? (_loading ? '' : emptyMessage),
                    style: TextStyle(fontSize: 11.5, color: muted)),
              )
            else
              SizedBox(
                height: 76,
                child: ListView.builder(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  itemExtent: _cardExtent,
                  itemCount: games.length,
                  itemBuilder: (context, index) {
                    while (_cards.length <= index) {
                      _cards.add(
                          FocusNode(debugLabel: 'scores-card-$index'));
                    }
                    return _card(games[index], index);
                  },
                ),
              ),
            if (_watchedFeeds != null && games.isNotEmpty)
              _feedsRow(_watchedFeeds!, games, muted),
          ]),
        ),
      ),
    );
  }
}
