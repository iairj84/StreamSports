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
/// next catalogue load, and both can be taken back here, because a blocked pair
/// is the app refusing to guess, not the viewer's last word.
///
/// A real account has thousands of stations, so the list is built lazily row by
/// row: building every station up front is what made this screen hang.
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
    final all = playlist.stations;
    // What each split or dismissal set aside, keyed by the station it came from.
    final setAside = <String, List<Station>>{};
    for (final station in all) {
      final from = station.splitFrom;
      if (from != null) (setAside[from] ??= <Station>[]).add(station);
    }
    final stations = all.where((station) => station.isStation).toList();
    final labels = <String, String>{
      for (final station in stations) station.id: station.labelFor(nameOf),
    };
    stations.sort((a, b) =>
        labels[a.id]!.toLowerCase().compareTo(labels[b.id]!.toLowerCase()));
    // A dismissal (or a split that left a single feed behind) removes the
    // parent id, so those groups have no station row to hang the undo on.
    final orphans = setAside.keys
        .where((id) => !all.any((station) => station.id == id))
        .toList()
      ..sort((a, b) => _labelOf(setAside[a]!, nameOf)
          .toLowerCase()
          .compareTo(_labelOf(setAside[b]!, nameOf).toLowerCase()));
    final empty = stations.isEmpty && orphans.isEmpty;
    // One flat row list, so the builder below never builds an entire station
    // (or the whole catalogue) to show the first screenful.
    final rows = <Object>[
      for (final station in stations) station,
      if (orphans.isNotEmpty) const _SplitApartHeader(),
      for (final id in orphans) id,
    ];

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
            child: empty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(tr('No stations yet.'),
                          textAlign: TextAlign.center),
                    ),
                  )
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      if (row is _SplitApartHeader) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
                          child: Text(tr('Split apart'),
                              style: Theme.of(context).textTheme.titleSmall),
                        );
                      }
                      if (row is String) {
                        return _SetAsideRow(
                          key: ValueKey('set-aside-$row'),
                          label: _namesOf(setAside[row]!, nameOf),
                          onRejoin: () => playlist.rejoinStation(row),
                        );
                      }
                      final station = row as Station;
                      return Column(
                        key: ValueKey('station-${station.id}'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                            child: Text(labels[station.id]!,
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
                          if (setAside[station.id] case final aside?)
                            _SetAsideRow(
                              key: ValueKey('set-aside-${station.id}'),
                              label: tr('Set aside: {names}', {
                                'names': _namesOf(aside, nameOf),
                              }),
                              onRejoin: () =>
                                  playlist.rejoinStation(station.id),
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

  /// The members of [group] as one readable list.
  String _namesOf(
      List<Station> group, String Function(StationMember member) nameOf) {
    final names = <String>[
      for (final station in group)
        for (final member in station.members)
          if (nameOf(member).isNotEmpty) nameOf(member),
    ];
    return names.join(', ');
  }

  /// The shortest member name, the same label a station would carry.
  String _labelOf(
      List<Station> group, String Function(StationMember member) nameOf) {
    final members = [for (final station in group) ...station.members];
    return Station(id: 'label', members: members).labelFor(nameOf);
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

/// Marks where the "Split apart" section starts in the flat row list.
class _SplitApartHeader {
  const _SplitApartHeader();
}

/// One group of feeds a split or a dismissal set aside, with the way back.
class _SetAsideRow extends StatelessWidget {
  const _SetAsideRow(
      {super.key, required this.label, required this.onRejoin});

  final String label;
  final VoidCallback onRejoin;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          TextButton(
            onPressed: onRejoin,
            child: Text(tr('Put back together')),
          ),
        ],
      ),
    );
  }
}
