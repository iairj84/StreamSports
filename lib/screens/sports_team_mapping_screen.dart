import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/sports.dart';
import '../services/playlist_manager.dart';
import '../services/sports_channel_matcher.dart';
import '../services/sports_service.dart' show savedSportsLeagues;
import '../services/sports_standings_service.dart';
import '../services/storage_service.dart';
import '../services/team_channel_proposals.dart';
import '../widgets/cached_channel_logo.dart';
import '../widgets/settings_scaffold.dart';
import '../widgets/sports_header_controls.dart' show showSportsDialog;
import '../widgets/sports_widgets.dart';
import '../widgets/tv_text_field_gate.dart';

/// Opens the "Team mapping" exercise.
Future<bool?> showTeamChannelMapping(BuildContext context) =>
    Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => const SportsTeamMappingScreen()));

/// Propose one channel per team for a league, review the rows, apply them.
///
/// A mapping is an ordinary team pick (`SportsChannelPicks.teams`), so applying
/// one needs no new storage and the hub already prefers it for every game with
/// that team. See `docs/superpowers/specs/
/// 2026-12-04-team-channel-mapping-design.md` (Phase 1).
class SportsTeamMappingScreen extends StatefulWidget {
  const SportsTeamMappingScreen(
      {super.key, this.standings, this.leagues, this.channels});

  /// Injectable for tests; the app uses the shared standings service.
  final SportsStandingsService? standings;
  final List<SportsLeague>? leagues;

  /// Injectable for tests; the app reads the browsable live channels.
  final List<Channel>? channels;

  @override
  State<SportsTeamMappingScreen> createState() =>
      _SportsTeamMappingScreenState();
}

class _TeamRow {
  _TeamRow(this.team, this.channel);

  final SportsTeam team;
  Channel? channel;
  bool skipped = false;
}

class _SportsTeamMappingScreenState extends State<SportsTeamMappingScreen> {
  late final StorageService _storage = context.read<StorageService>();
  late final _standings = widget.standings ?? SportsStandingsService.instance;
  late final SportsChannelPicks _picks = SportsChannelPicks.load(_storage);
  late final List<SportsLeague> _leagues = _leagueList();

  SportsLeague? _league;
  bool _loading = false, _busy = false;
  String? _error;
  List<_TeamRow> _rows = const [];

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

  Future<void> _open(SportsLeague league) async {
    setState(() {
      _league = league;
      _loading = true;
      _error = null;
      _rows = const [];
    });
    try {
      final standings = await _standings.teamDirectory(league);
      final teams = [
        for (final table in standings.tables)
          for (final row in table.rows) row.team,
      ];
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
      if (!mounted) return;
      setState(() {
        _rows = [
          for (final team in teams)
            _TeamRow(team, byId[saved[team.id]] ?? proposed[team.id]),
        ];
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = tr("Couldn't load teams");
      });
    }
  }

  Future<void> _change(_TeamRow row) async {
    final channel = await showSportsDialog<Channel>(
        context: context,
        builder: (_) => _ChannelSearchDialog(
            title: tr('Channel for {name}', {'name': row.team.name}),
            channels: _channels));
    if (channel == null || !mounted) return;
    setState(() {
      row.channel = channel;
      row.skipped = false;
    });
  }

  int get _applicable =>
      _rows.where((row) => !row.skipped && row.channel != null).length;

  Future<void> _applyAll() async {
    final league = _league;
    if (league == null || _busy) return;
    final writes = <String, String>{
      for (final row in _rows)
        if (!row.skipped && row.channel != null)
          '${league.id}:${row.team.id}': row.channel!.id,
    };
    if (writes.isEmpty) return;
    setState(() => _busy = true);
    await _picks.setTeamFeeds(writes);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final league = _league;
    return SettingsScaffold(
      title: tr('Team mapping'),
      body: league == null ? _chooser(context) : _leagueBody(context, league),
    );
  }

  /// The league chooser: how much is already mapped, and a row to open.
  Widget _chooser(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(
        tr('Propose a channel for every team. A mapped team channel is used for every game with that team.'),
        style: theme.textTheme.bodySmall,
      ),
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
                      _league = null;
                      _rows = const [];
                    })),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(league.name, style: theme.textTheme.titleMedium),
            Text(
              tr('{n} of {total} teams mapped',
                  {'n': mapped, 'total': _rows.isEmpty ? '—' : '${_rows.length}'}),
              style: theme.textTheme.bodySmall,
            ),
          ]),
        ),
        FilledButton(
          onPressed: _busy || _applicable == 0 ? null : _applyAll,
          child: Text(tr('Apply all')),
        ),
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
                  onPressed: _busy ? null : () => _change(row),
                  child: Text(tr('Change'))),
              TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => row.skipped = !row.skipped),
                  child: Text(row.skipped ? tr('Skipped') : tr('Skip'))),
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
                        leading: CachedChannelLogo(
                            url: channel.logoUrl, size: 24),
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
