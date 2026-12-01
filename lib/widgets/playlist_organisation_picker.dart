import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../models/m3u_group.dart';
import 'playlist_organisation_preview.dart';

/// Changing presentation never reimports the playlist or rewrites channel IDs.
class PlaylistOrganisationPicker extends StatelessWidget {
  const PlaylistOrganisationPicker(
      {super.key, required this.value, required this.onChanged, this.groups});
  final String value;
  final ValueChanged<String>? onChanged;

  /// The playlist's cached Live TV categories, for the preview. Read when the
  /// preview opens, so it can stay null (no preview) for a playlist that does
  /// not exist yet.
  final List<M3uGroup> Function()? groups;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            key: ValueKey(value),
            initialValue: value,
            isExpanded: true,
            decoration:
                const InputDecoration(labelText: 'Playlist organisation'),
            items: const [
              DropdownMenuItem(
                  value: 'organised',
                  child: Text('Organise with StreamSports')),
              DropdownMenuItem(
                  value: 'provider', child: Text('Keep provider categories')),
            ],
            onChanged: onChanged == null
                ? null
                : (v) {
                    if (v != null) onChanged!(v);
                  },
          ),
          const SizedBox(height: 8),
          Text(
              value == 'provider'
                  ? 'Original Live TV, Movies and Series categories. You can change this later.'
                  : 'Tidy Live TV groups and organised Movies and Series folders. Original streams, guide links and favorites stay unchanged.',
              style: Theme.of(context).textTheme.bodySmall),
          if (groups != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: Text(tr('Preview organised Live TV folders')),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) =>
                      PlaylistOrganisationPreview(groups: groups!()),
                ),
              ),
            ),
        ],
      );
}
