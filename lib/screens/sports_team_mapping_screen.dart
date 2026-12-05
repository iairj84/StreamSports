import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/sports.dart';
import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';
import '../services/sports_service.dart';
import '../services/sports_standings_service.dart';
import '../services/storage_service.dart';
import '../services/team_channel_proposals.dart';
import '../widgets/cached_channel_logo.dart';
import '../widgets/settings_scaffold.dart';
import '../widgets/sports_header_controls.dart' show showSportsDialog;
import '../widgets/sports_widgets.dart';
import '../widgets/tv_text_field_gate.dart';

/// Opens the "Team mapping" exercise.
Future<void> showTeamChannelMapping(BuildContext context) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => const SportsTeamMappingScreen()));

/// Propose one channel per team for a league, review the rows, apply them, and
/// clear saved mappings.
///
/// A mapping is an ordinary team pick (`SportsChannelPicks.teams`), so applying
/// one needs no new storage and the hub already prefers it for every game with
/// that team. See `docs/superpowers/specs/
/// 2026-12-04-team-channel-mapping-design.md` (Phase 1).
class SportsTeamMappingScreen extends StatefulWidget {
  const SportsTeamMappingScreen(
      {super.key, this.standings, this.leagues, this.channels, this.scores});

  /// Injectable for tests; the app uses the shared standings service.
  final SportsStandingsService? standings;
  final List<SportsLeague>? leagues;

  /// Injectable for tests; the app reads the browsable live channels.
  final List<Channel>? channels;

  /// Injectable for tests; the app uses the scores service to see which teams
  /// actually play, so the exercise proposes a fixture list and not a roster.
  final SportsService? scores;

  @override
  State<SportsTeamMappingScreen> createState() =>
      _SportsTeamMappingScreenState();
}

typedef _TeamRow = ({SportsTeam team, Channel? channel});

class _SportsTeamMappingScreenState extends State<SportsTeamMappingScreen> {
  late final StorageService _storage = context.read<StorageService>();
  late final _standings = widget.standings ?? SportsStandingsService.instance;
  late final _scores = widget.scores ?? SportsService.instance;
  late final SportsChannelPicks _picks = SportsChannelPicks.load(_storage);
  late final List<SportsLeague> _leagues = _leagueList();

  SportsLeague? _league;
  bool _loading = false, _busy = false;

  /// Which `_open` is the current one. The fixture reads make a load long
  /// enough to walk away from, and a late answer from a league the viewer has
  /// left must not paint its teams under the next league's title: Apply reads
  /// `_league`, so those rows would be written as `<new league>:<old team>`.
  int _openToken = 0;
  String? _error;
  List<_TeamRow> _rows = const [];

  /// What the current league's rows are built from: the whole roster, the
  /// channels, the proposals, the saved mappings and the teams that play.
  List<SportsTeam> _roster = const [];
  Map<String, Channel> _channelsById = const {};
  Map<String, Channel> _proposed = const {};
  Map<String, String> _savedFeeds = const {};
  Set<String> _playing = const {};

  /// The viewer asked for the whole roster of a league that has fixtures.
  bool _showAll = false;

  /// Teams whose row the viewer skipped; the channel stays visible but is not
  /// written. Kept beside [_rows] so a row is a plain value.
  final _skipped = <String>{};

  /// Leagues whose saved rows are showing in the "Saved mappings" section. A
  /// league can hold thirty mappings, so the list opens with one line per
  /// league instead of a wall of rows.
  final _expanded = <String>{};

  @override
  void initState() {
    super.initState();
    // Mappings applied before the roster was remembered list raw team ids in
    // the saved section; one roster per mapped league fills their names in.
    WidgetsBinding.instance.addPostFrameCallback((_) => _backfillNames());
  }

  /// Keeps a roster's names and logos beside the picks, so a saved mapping can
  /// name its team later. `SportsFollows` only remembers teams the viewer
  /// follows, which is why an applied league used to read "17" and not
  /// "Brooklyn Nets".
  Future<void> _rememberNames(
      SportsLeague league, Iterable<SportsTeam> teams) async {
    final names = _storage.getSportsTeamNames();
    final logos = _storage.getSportsTeamLogos();
    final addedNames = <String, String>{};
    final addedLogos = <String, String>{};
    for (final team in teams) {
      final key = FollowedTeam(league.id, team.id).key;
      if (names[key] != team.name) addedNames[key] = team.name;
      if (team.logoUrl != null && logos[key] != team.logoUrl) {
        addedLogos[key] = team.logoUrl!;
      }
    }
    if (addedNames.isEmpty && addedLogos.isEmpty) return;
    // Merged, never replaced: Sports follows writes the same map for the teams
    // it saw, and a wholesale write here would drop them.
    await _storage.mergeSportsTeamNames(addedNames);
    await _storage.mergeSportsTeamLogos(addedLogos);
  }

  Future<void> _backfillNames() async {
    final names = _storage.getSportsTeamNames();
    final mapped = <String>{
      for (final key in _picks.allFeeds().keys)
        if (key != SportsChannelPicks.redZoneKey &&
            !key.endsWith(':*') &&
            key.contains(':'))
          key.substring(0, key.indexOf(':')),
    };
    for (final id in mapped) {
      SportsLeague? league;
      for (final known in _leagues) {
        if (known.id == id) league = known;
      }
      league ??= sportsLeagueById(id);
      if (league == null || league.kind != SportsKind.team) continue;
      final missing = _picks
          .feedsOf(id)
          .keys
          .any((teamId) => !names.containsKey('$id|$teamId'));
      if (!missing) continue;
      try {
        final standings = await _standings.teamDirectory(league);
        await _rememberNames(league, [
          for (final table in standings.tables)
            for (final row in table.rows) row.team,
        ]);
        if (!mounted) return;
        setState(() {});
      } catch (_) {
        // Names are cosmetic: the id stays readable and the row still clears.
      }
    }
  }

  List<SportsLeague> _leagueList() {
    final injected = widget.leagues;
    if (injected != null) return injected;
    final saved = savedSportsLeagues(_storage);
    final source = saved.isEmpty ? kSportsLeagues : saved;
    return [
      for (final league in source)
        if (league.kind == SportsKind.team) league,
    ];
  }

  List<Channel> get _channels =>
      widget.channels ?? context.read<PlaylistManager>().visibleLiveChannels;

  String _leagueName(String id) => sportsLeagueById(id)?.shortName ?? id;

  Future<void> _open(SportsLeague league) async {
    final token = ++_openToken;
    setState(() {
      _league = league;
      _loading = true;
      _error = null;
      _rows = const [];
      _skipped.clear();
    });
    try {
      final standings = await _standings.teamDirectory(league);
      final teams = [
        for (final table in standings.tables)
          for (final row in table.rows) row.team,
      ];
      await _rememberNames(league, teams);
      final channels = _channels;
      final proposed = <String, Channel>{
        for (final proposal in proposeTeamChannels(
            league: league,
            teams: teams,
            channels: channels,
            preferredPlaylistId: _storage.getSportsPreferredPlaylistId(),
            playlistNames: {
              for (final profile in _storage.getPlaylists())
                profile.id: profile.name,
            }))
          proposal.team.id: proposal.channel,
      };
      final saved = _picks.feedsOf(league.id);
      final byId = {for (final channel in channels) channel.id: channel};
      final playing = await _teamsPlaying(league);
      if (!mounted || token != _openToken) return;
      setState(() {
        _roster = teams;
        _channelsById = byId;
        _proposed = proposed;
        _savedFeeds = saved;
        _playing = playing;
        _showAll = false;
        _loading = false;
        _rebuildRows();
      });
    } catch (_) {
      if (!mounted || token != _openToken) return;
      setState(() {
        _loading = false;
        _error = tr("Couldn't load teams");
      });
    }
  }

  /// The teams with a fixture on the first day this league has one, looking
  /// three days out: a quiet Tuesday otherwise listed the whole roster, which
  /// is the labour the exercise exists to remove.
  ///
  /// Yesterday's card is read too, for its live games only: a fixture that
  /// started last night and is still running belongs on the list even though
  /// its day has moved on. All four cards go out at once - one after another
  /// they held the screen on four round trips before a single row appeared.
  Future<Set<String>> _teamsPlaying(SportsLeague league) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final cards = await Future.wait([
      _gamesOn(league, today.subtract(const Duration(days: 1))),
      for (var offset = 0; offset < 3; offset++)
        _gamesOn(league, today.add(Duration(days: offset))),
    ]);
    final live = <String>{
      for (final game in cards.first)
        if (game.isLive)
          for (final side in [game.first, game.second]) side.id,
    };
    // Home-first day with any fixture wins; an empty day moves the window on
    // without dropping last night's running games.
    for (final games in cards.skip(1)) {
      final teams = <String>{
        for (final game in games)
          for (final side in [game.first, game.second]) side.id,
      };
      if (teams.isNotEmpty) return {...live, ...teams};
    }
    return live;
  }

  Future<List<SportsGame>> _gamesOn(SportsLeague league, DateTime day) async {
    try {
      return await _scores.gamesForDay([league], day);
    } catch (_) {
      // A feed this device cannot read must not empty the exercise.
      return const <SportsGame>[];
    }
  }

  /// With no fixture found there is nothing to narrow by, so the whole roster
  /// shows as it always did rather than an empty screen.
  bool get _showingAll => _showAll || _playing.isEmpty;

  /// Fixtures to review, not a league directory: the teams that play next plus
  /// any saved mapping, so a review never hides one. Rows that are not shown
  /// are not applied either.
  void _rebuildRows() {
    _rows = [
      for (final team in _roster)
        if (_showingAll ||
            _playing.contains(team.id) ||
            _savedFeeds.containsKey(team.id))
          (
            team: team,
            channel:
                _channelsById[_savedFeeds[team.id]] ?? _proposed[team.id],
          ),
    ];
  }

  Future<void> _change(SportsTeam team) async {
    final channel = await showSportsDialog<Channel>(
        context: context,
        builder: (_) => _ChannelSearchDialog(
            title: tr('Channel for {name}', {'name': team.name}),
            channels: _channels));
    if (channel == null || !mounted) return;
    setState(() {
      _rows = [
        for (final row in _rows)
          row.team.id == team.id ? (team: team, channel: channel) : row,
      ];
      _skipped.remove(team.id);
    });
  }

  int get _applicable =>
      _rows.where((row) => !_skipped.contains(row.team.id) && row.channel != null)
          .length;

  Future<void> _applyAll() async {
    final league = _league;
    if (league == null || _busy) return;
    final writes = <String, String>{
      for (final row in _rows)
        if (!_skipped.contains(row.team.id) && row.channel != null)
          '${league.id}:${row.team.id}': row.channel!.id,
    };
    if (writes.isEmpty) return;
    setState(() => _busy = true);
    await _picks.setTeamFeeds(writes);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  /// Removes [keys] from the saved list and nothing else: game picks and this
  /// TV's rejections are untouched. Rows of an open league keep their channel,
  /// which is still a valid proposal.
  Future<void> _clear(Set<String> keys) async {
    if (keys.isEmpty) return;
    await _picks.clearTeamFeeds(keys);
    if (!mounted) return;
    setState(_skipped.clear);
  }

  Future<void> _clearAll(
      {required int teams, required int series, required bool redZone}) async {
    String count(int n, String noun) =>
        tr('{n} {noun} channel{s}', {'n': n, 'noun': noun, 's': n == 1 ? '' : 's'});
    final parts = [
      if (teams > 0) count(teams, tr('team')),
      if (series > 0) count(series, tr('series')),
      if (redZone) tr('NFL RedZone'),
    ];
    if (parts.isEmpty) return;
    final confirmed = await showSportsDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              content: Text(tr('Clear {what}?', {'what': parts.join(', ')})),
              actions: [
                TextButton(
                    onPressed: () => Navigator.of(dialog).pop(false),
                    child: Text(tr('Cancel'))),
                TextButton(
                    onPressed: () => Navigator.of(dialog).pop(true),
                    child: Text(tr('Clear'))),
              ],
            ));
    if (confirmed != true || !mounted) return;
    await _clear(_picks.allFeeds().keys.toSet());
  }

  @override
  Widget build(BuildContext context) {
    final league = _league;
    return SettingsScaffold(
      title: tr('Team mapping'),
      body: league == null ? _chooser(context) : _leagueBody(context, league),
    );
  }

  /// The league chooser: what is already saved, and a row per league.
  Widget _chooser(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(
        tr('Propose a channel for the teams that play next. A mapped team channel is used for every game with that team.'),
        style: theme.textTheme.bodySmall,
      ),
      ..._saved(context),
      const SizedBox(height: 12),
      if (_leagues.isEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(tr(
              'No leagues are shown yet. Choose leagues in Sports options first.')),
        ),
      for (final league in _leagues)
        ListTile(
          leading: SportsLogo(
              url: league.logoUrl, size: 28, fallback: league.shortName),
          title: Text(league.name),
          subtitle: Text(tr('{n} mapped',
              {'n': _picks.feedsOf(league.id).length})),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(league),
        ),
    ]);
  }

  /// Every saved "always" choice, grouped so a row, a league or the whole list
  /// can be cleared. A row whose channel has left the playlists still shows, so
  /// it can be cleared rather than silently kept.
  List<Widget> _saved(BuildContext context) {
    final all = _picks.allFeeds();
    if (all.isEmpty) return const [];
    final theme = Theme.of(context);
    final channelById = {for (final channel in _channels) channel.id: channel};
    final playlists = {
      for (final profile in _storage.getPlaylists()) profile.id: profile.name,
    };
    final names = _storage.getSportsTeamNames();
    final logos = _storage.getSportsTeamLogos();
    final byLeague = <String, List<String>>{};
    final series = <String>[];
    var redZone = false;
    for (final key in all.keys) {
      if (key == SportsChannelPicks.redZoneKey) {
        redZone = true;
        continue;
      }
      final split = key.indexOf(':');
      if (split <= 0) continue;
      if (key.endsWith(':*')) {
        series.add(key);
      } else {
        (byLeague[key.substring(0, split)] ??= <String>[]).add(key);
      }
    }
    final teamCount =
        byLeague.values.fold<int>(0, (sum, keys) => sum + keys.length);
    if (teamCount == 0 && series.isEmpty && !redZone) return const [];

    Widget channelLine(String key) {
      final channel = channelById[all[key]];
      final playlist = channel == null ? null : playlists[channel.playlistId];
      return Row(children: [
        if (channel != null) ...[
          CachedChannelLogo(url: channel.logoUrl, size: 18),
          const SizedBox(width: 6),
        ],
        Expanded(
            child: Text(channel?.name ?? tr('Channel missing'),
                maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (playlist != null)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Text(playlist,
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ),
      ]);
    }

    Widget leagueBadge(String id) {
      final league = sportsLeagueById(id);
      return SportsLogo(
          url: league?.logoUrl,
          size: 24,
          fallback: league?.shortName ?? id.toUpperCase());
    }

    Widget clearRow(Set<String> keys) =>
        TextButton(onPressed: () => _clear(keys), child: Text(tr('Clear')));

    Widget group(String title, Set<String> keys, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: [
            Expanded(
                child: Text(title,
                    style: theme.textTheme.labelLarge,
                    overflow: TextOverflow.ellipsis)),
            trailing ?? clearRow(keys),
          ]),
        );

    return [
      Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 4),
        child: Row(children: [
          Expanded(
              child: Text(tr('Saved mappings'),
                  style: theme.textTheme.titleSmall)),
          TextButton(
              onPressed: () => _clearAll(
                  teams: teamCount, series: series.length, redZone: redZone),
              child: Text(tr('Clear all'))),
        ]),
      ),
      for (final entry in byLeague.entries) ...[
        ListTile(
          dense: true,
          leading: Icon(_expanded.contains(entry.key)
              ? Icons.expand_less
              : Icons.expand_more),
          title: Text(
              tr('{name} team channels', {'name': _leagueName(entry.key)}),
              style: theme.textTheme.labelLarge,
              overflow: TextOverflow.ellipsis),
          trailing: TextButton(
              onPressed: () => _clear(entry.value.toSet()),
              child: Text(tr('Clear league'))),
          onTap: () => setState(() => _expanded.contains(entry.key)
              ? _expanded.remove(entry.key)
              : _expanded.add(entry.key)),
        ),
        if (_expanded.contains(entry.key))
          for (final key in entry.value)
            ListTile(
              dense: true,
              leading: SportsLogo(
                  url: logos[key.replaceFirst(':', '|')],
                  size: 24,
                  fallback: key.substring(key.indexOf(':') + 1).toUpperCase()),
              title: Text(names[key.replaceFirst(':', '|')] ??
                  key.substring(key.indexOf(':') + 1)),
              subtitle: channelLine(key),
              trailing: clearRow({key}),
            ),
      ],
      if (series.isNotEmpty) ...[
        group(tr('Series channels'), series.toSet()),
        for (final key in series)
          ListTile(
            dense: true,
            leading: leagueBadge(key.substring(0, key.indexOf(':'))),
            title: Text(_leagueName(key.substring(0, key.indexOf(':')))),
            subtitle: channelLine(key),
            trailing: clearRow({key}),
          ),
      ],
      if (redZone)
        ListTile(
          dense: true,
          leading: leagueBadge('nfl'),
          title: Text(tr('NFL RedZone')),
          subtitle: channelLine(SportsChannelPicks.redZoneKey),
          trailing: clearRow({SportsChannelPicks.redZoneKey}),
        ),
    ];
  }

  Widget _leagueBody(BuildContext context, SportsLeague league) {
    final theme = Theme.of(context);
    final mapped = _picks.feedsOf(league.id).length;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        IconButton(
            tooltip: tr('Leagues'),
            icon: const Icon(Icons.arrow_back),
            onPressed: _busy
                ? null
                : () => setState(() {
                      // Leaving cancels the load: its teams belong to the league
                      // being closed, not to whichever league opens next.
                      _openToken++;
                      _loading = false;
                      _league = null;
                      _rows = const [];
                    })),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(league.name, style: theme.textTheme.titleMedium),
            Text(
              tr('{n} of {total} teams mapped', {
                'n': mapped,
                'total': _loading ? '—' : '${_roster.length}',
              }),
              style: theme.textTheme.bodySmall,
            ),
          ]),
        ),
        FilledButton(
          onPressed: _busy || _applicable == 0 ? null : _applyAll,
          child: Text(tr('Apply all')),
        ),
      ]),
      if (!_loading && _error == null && _playing.isNotEmpty)
        Row(children: [
          Expanded(
            child: Text(
                tr('{n} teams play next', {'n': '${_playing.length}'}),
                style: theme.textTheme.bodySmall),
          ),
          TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _showAll = !_showAll;
                        _rebuildRows();
                      }),
              child: Text(_showAll
                  ? tr('Only teams that play')
                  : tr('Show all {n} teams', {'n': '${_roster.length}'}))),
        ]),
      const SizedBox(height: 8),
      if (_loading)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (_error != null)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            FilledButton(
                onPressed: () => _open(league), child: Text(tr('Retry'))),
          ]),
        )
      else
        for (final row in _rows)
          ListTile(
            leading: SportsLogo(
                url: row.team.logoUrl,
                size: 28,
                fallback: row.team.abbreviation,
                color: row.team.color),
            title: Text(row.team.name),
            subtitle: Row(children: [
              if (row.channel case final channel?) ...[
                CachedChannelLogo(url: channel.logoUrl, size: 18),
                const SizedBox(width: 6),
                Expanded(
                    child: Text(channel.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
              ] else
                Text(tr('Nothing found')),
            ]),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              TextButton(
                  onPressed: _busy ? null : () => _change(row.team),
                  child: Text(tr('Change'))),
              TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _skipped.contains(row.team.id)
                          ? _skipped.remove(row.team.id)
                          : _skipped.add(row.team.id)),
                  child: Text(_skipped.contains(row.team.id)
                      ? tr('Skipped')
                      : tr('Skip'))),
            ]),
          ),
    ]);
  }
}

/// Search every browsable channel by name and pick one. The mapping screen has
/// no fixture, so this is deliberately not the game picker.
class _ChannelSearchDialog extends StatefulWidget {
  const _ChannelSearchDialog({required this.title, required this.channels});

  final String title;
  final List<Channel> channels;

  @override
  State<_ChannelSearchDialog> createState() => _ChannelSearchDialogState();
}

class _ChannelSearchDialogState extends State<_ChannelSearchDialog> {
  final _query = TextEditingController();
  String _text = '';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Channel> get _results {
    final terms = _text.toLowerCase().split(RegExp(r'\s+'))
      ..removeWhere((term) => term.isEmpty);
    final rows = <Channel>[];
    for (final channel in widget.channels) {
      final name = channel.name.toLowerCase();
      if (terms.every(name.contains)) rows.add(channel);
      if (rows.length >= 200) break;
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title, style: const TextStyle(fontSize: 15)),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(children: [
          FocusNodeOwner(
            builder: (context, node) => TvTextFieldGate(
              focusNode: node,
              builder: (context, readOnly) => TextField(
                controller: _query,
                focusNode: node,
                readOnly: readOnly,
                decoration: InputDecoration(
                  hintText: tr('Search channels'),
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (value) => setState(() => _text = value),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _results.isEmpty
                ? Center(child: Text(tr('No channels found.')))
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (context, i) {
                      final channel = _results[i];
                      return ListTile(
                        dense: true,
                        leading:
                            CachedChannelLogo(url: channel.logoUrl, size: 24),
                        title: Text(channel.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(channel.group,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => Navigator.of(context).pop(channel),
                      );
                    },
                  ),
          ),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('Close'))),
      ],
    );
  }
}
