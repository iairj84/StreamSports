import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../models/channel.dart';
import '../../models/station.dart';
import '../../services/playlist_manager.dart';
import '../../widgets/settings_scaffold.dart';

/// The stations the guide and the player share: one service the viewer's
/// playlists each carry a copy of. Splitting a member says "this is a different
/// channel"; dismissing says "none of these belong together" — both survive the
/// next catalogue load, which is the whole point of showing them here.
class StationScreen extends StatelessWidget {
  const StationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final playlist = context.watch<PlaylistManager>();
    String nameOf(StationMember member) =>
        playlist
            .resolveChannelLink(
                (playlistId: member.playlistId, rawId: member.rawId))
            ?.name ??
        '';
    final stations = playlist.stations.where((station) => station.isStation).toList()
      ..sort((a, b) => a
          .labelFor(nameOf)
          .toLowerCase()
          .compareTo(b.labelFor(nameOf).toLowerCase()));

    return SettingsScaffold(
      title: tr('Stations'),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text(tr(
                'The same channel carried by more than one playlist. Playback tries every feed here before showing a failure.')),
          ),
          Expanded(
            child: stations.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(tr('No stations yet.'),
                          textAlign: TextAlign.center),
                    ),
                  )
                : ListView.builder(
                    itemCount: stations.length,
                    itemBuilder: (context, i) {
                      final station = stations[i];
                      return Column(
                        key: ValueKey('station-${station.id}'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                            child: Text(station.labelFor(nameOf),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    Theme.of(context).textTheme.titleMedium),
                          ),
                          for (final channel in playlist.membersFor(station))
                            ListTile(
                              title: Text(channel.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              subtitle:
                                  Text(_memberSubtitle(playlist, channel)),
                              trailing: TextButton(
                                onPressed: () =>
                                    playlist.splitStation(channel),
                                child: Text(tr('Split')),
                              ),
                            ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: TextButton.icon(
                                icon: const Icon(Icons.link_off),
                                label: Text(tr('Not the same channel')),
                                onPressed: () =>
                                    playlist.dismissStation(station),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// Where this feed comes from, plus the manual link when it has one — the two
  /// mechanisms on one row, so a viewer can see both without leaving Settings.
  String _memberSubtitle(PlaylistManager playlist, Channel channel) {
    final own = playlist.playlistNameFor(channel.playlistId);
    final link = playlist.channelLinkFor(channel);
    final target = link == null ? null : playlist.resolveChannelLink(link);
    if (target == null) return own;
    return '$own — ${tr('Linked to {p}: {name}', {
          'p': playlist.playlistNameFor(target.playlistId),
          'name': target.name
        })}';
  }
}
