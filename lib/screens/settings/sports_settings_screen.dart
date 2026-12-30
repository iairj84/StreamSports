import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/app_preferences.dart';
import '../../services/kickoff_reminders.dart';
import '../../services/sports_follows.dart';
import '../../services/storage_service.dart';
import '../../widgets/settings_scaffold.dart';
import '../../widgets/settings_section.dart';
import '../../widgets/sports_header_controls.dart'
    show showSportsCardSizeSheet, sportsCardSizeLabel;
import '../../widgets/tv_menu_tile.dart';
import '../../widgets/tv_switch_list_tile.dart';
import '../sports_league_manager_screen.dart';
import '../sports_team_mapping_screen.dart';
import '../sports_teams_screen.dart';

/// Settings > Sports: the configuration the Sports hub keeps behind its own
/// gear, in one place, plus the switch that hides the hub itself.
///
/// This is a second door, not a move: every row writes the same storage key
/// the hub's sheets write, and the hub re-reads them when this screen pops
/// (see `SportsScreen.didPopNext`).
class SportsSettingsScreen extends StatefulWidget {
  const SportsSettingsScreen({super.key});

  @override
  State<SportsSettingsScreen> createState() => _SportsSettingsScreenState();
}

class _SportsSettingsScreenState extends State<SportsSettingsScreen> {
  late final StorageService _storage;

  late bool _hideScores;
  late bool _hideMyTeamsScores;
  late bool _showOdds;
  late bool _kickoffReminders;
  late String _cardSize;

  @override
  void initState() {
    super.initState();
    _storage = context.read<StorageService>();
    _hideScores = _storage.getSportsHideScores();
    _hideMyTeamsScores = _storage.getSportsHideMyTeamsScores();
    _showOdds = _storage.getSportsShowOdds();
    _kickoffReminders = _storage.getSportsKickoffReminders();
    _cardSize = _storage.getSportsCardSize();
  }

  Future<void> _pickCardSize() async {
    final choice =
        await showSportsCardSizeSheet(context, selected: _cardSize);
    if (choice == null || !mounted || choice == _cardSize) return;
    setState(() => _cardSize = choice);
    await _storage.setSportsCardSize(choice);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<AppPreferences>();
    return SettingsScaffold(
        title: tr('Sports'),
        body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              SettingsSection(title: tr('Sports hub'), children: [
                TvSwitchListTile(
                    key: const ValueKey('sports-hub-switch'),
                    title: Text(tr('Show the Sports hub')),
                    subtitle: Text(tr(
                        'Off hides Sports from the menus. Leagues, teams and channel picks stay saved.')),
                    value: !prefs.hideSports,
                    onChanged: (value) => prefs.setHideSports(!value)),
                TvMenuTile(
                    key: const ValueKey('sports-leagues'),
                    icon: Icons.tune,
                    title: tr('Leagues'),
                    subtitle: tr('Pick the competitions Sports shows.'),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) =>
                            const SportsLeagueManagerScreen()))),
                TvMenuTile(
                    key: const ValueKey('sports-teams'),
                    icon: Icons.groups_outlined,
                    title: tr('Teams'),
                    // The hub's own favourites view: "Add favorite" is the
                    // first thing on it, instead of a star the viewer has to
                    // find at the end of a standings row.
                    subtitle: tr(
                        'Highlight the teams and athletes you follow.'),
                    // A fresh follow list per visit: the Teams screen is the
                    // one place that changes it.
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => SportsTeamsScreen(
                            follows: SportsFollows.load(_storage),
                            favorites: true)))),
                TvMenuTile(
                    key: const ValueKey('sports-team-channels'),
                    icon: Icons.subdirectory_arrow_right,
                    title: tr('Team channels'),
                    subtitle: tr('Give a team its own channel.'),
                    onTap: () => showTeamChannelMapping(context)),
              ]),
              SettingsSection(title: tr('Reminders'), children: [
                TvSwitchListTile(
                    key: const ValueKey('sports-kickoff-reminders-switch'),
                    title: Text(tr('Kickoff reminders')),
                    subtitle: Text(tr(
                        'Show a banner 10 minutes before your teams play.')),
                    value: _kickoffReminders,
                    onChanged: (value) {
                      setState(() => _kickoffReminders = value);
                      _storage.setSportsKickoffReminders(value);
                      KickoffReminders.instance.refreshNow();
                    }),
              ]),
              SettingsSection(title: tr('Scores & display'), children: [
                TvSwitchListTile(
                    key: const ValueKey('sports-scores-switch'),
                    title: Text(tr('Hide scores')),
                    value: _hideScores,
                    onChanged: (value) {
                      setState(() => _hideScores = value);
                      _storage.setSportsHideScores(value);
                    }),
                TvSwitchListTile(
                    key: const ValueKey('sports-my-teams-scores-switch'),
                    title: Text(tr('Hide scores for my teams')),
                    value: _hideMyTeamsScores,
                    onChanged: (value) {
                      setState(() => _hideMyTeamsScores = value);
                      _storage.setSportsHideMyTeamsScores(value);
                    }),
                TvSwitchListTile(
                    key: const ValueKey('sports-odds-switch'),
                    title: Text(tr('Betting lines')),
                    value: _showOdds,
                    onChanged: (value) {
                      setState(() => _showOdds = value);
                      _storage.setSportsShowOdds(value);
                    }),
                TvMenuTile(
                    key: const ValueKey('sports-card-size'),
                    icon: Icons.grid_view_outlined,
                    title: tr('Game card size'),
                    subtitle: sportsCardSizeLabel(_cardSize),
                    onTap: _pickCardSize),
              ]),
            ]));
  }
}
