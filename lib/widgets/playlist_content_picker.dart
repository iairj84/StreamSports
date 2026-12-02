import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/playlist_profile.dart';
import '../services/playlist_manager.dart';
import 'tv_menu_tile.dart';
import 'tv_switch_list_tile.dart';

/// Picks a playlist's Sports scope. Tapping a row applies it straight away:
/// there is nothing to combine, and a TV viewer should not have to find Save.
Future<void> choosePlaylistSportsScope(
    BuildContext context, PlaylistProfile profile) async {
  const options = [
    (
      PlaylistSportsScope.everything,
      Icons.sports,
      'Match and browse',
      'Suggested by Sports and shown on Live TV.'
    ),
    (
      PlaylistSportsScope.sportsOnly,
      Icons.sports_soccer,
      'Sports only',
      'Suggested by Sports, kept out of Live TV, the guide and its EPG. Movies and series stay available.'
    ),
    (
      PlaylistSportsScope.off,
      Icons.visibility_off_outlined,
      'Off',
      'Not suggested by Sports. Still browsable and searchable by hand.'
    ),
  ];
  final current = profile.sportsScope;
  final choice = await showDialog<PlaylistSportsScope>(
      context: context,
      builder: (context) => AlertDialog(
              title: const Text('Sports in this playlist'),
              content: SizedBox(
                  width: 430,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final (scope, icon, title, subtitle) in options)
                      TvMenuTile(
                          icon: icon,
                          title: title,
                          subtitle: subtitle,
                          trailing: scope == current
                              ? const Icon(Icons.check_circle, size: 20)
                              : const SizedBox.shrink(),
                          onTap: () => Navigator.pop(context, scope)),
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel')),
              ]));
  if (choice == null || choice == current || !context.mounted) return;
  await context
      .read<PlaylistManager>()
      .setPlaylistSportsScope(profile.id, choice);
}

Future<void> choosePlaylistContent(
    BuildContext context, PlaylistProfile profile) async {
  var live = profile.includeLive,
      movies = profile.includeMovies,
      series = profile.includeSeries;
  final result = await showDialog<(bool, bool, bool)>(
      context: context,
      builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
                  title: const Text('Content from this playlist'),
                  content: SizedBox(
                      width: 430,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        TvSwitchListTile(
                            title: const Text('Live TV'),
                            subtitle:
                                const Text('Channels and program guide'),
                            value: live,
                            onChanged: (v) => update(() => live = v)),
                        TvSwitchListTile(
                            title: const Text('Movies'),
                            subtitle: const Text('On-demand films'),
                            value: movies,
                            onChanged: (v) => update(() => movies = v)),
                        TvSwitchListTile(
                            title: const Text('Series'),
                            subtitle: const Text('Seasons and episodes'),
                            value: series,
                            onChanged: (v) => update(() => series = v)),
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: live || movies || series
                            ? () =>
                                Navigator.pop(context, (live, movies, series))
                            : null,
                        child: const Text('Save')),
                  ])));
  if (result == null || !context.mounted) return;
  await context.read<PlaylistManager>().setPlaylistContent(profile.id,
      live: result.$1, movies: result.$2, series: result.$3);
}
