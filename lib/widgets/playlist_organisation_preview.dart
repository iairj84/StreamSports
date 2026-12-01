import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../models/m3u_group.dart';
import '../utils/live_category_folders.dart';
import 'live_category_icon.dart';

/// What "Organise with StreamSports" would produce for one playlist, built from
/// the categories already cached on the device: no provider request, no
/// catalogue change, nothing written.
///
/// The picker describes the two layouts in a sentence, and the choice regroups
/// the whole Live TV rail at once, so the folders are worth seeing before the
/// viewer commits to them.
class PlaylistOrganisationPreview extends StatelessWidget {
  const PlaylistOrganisationPreview({super.key, required this.groups});

  /// This playlist's cached Live TV categories.
  final List<M3uGroup> groups;

  /// A very large provider can yield thousands of rows; the dialog shows the
  /// shape of the tree, so it stops painting long before that and says so.
  static const maxRows = 400;

  @override
  Widget build(BuildContext context) {
    final tree = buildLiveCategoryTree(groups,
        layouts: {for (final group in groups) group.playlistId: 'organised'});
    final rows = <Widget>[];
    var folders = 0, categories = 0, truncated = false;

    void walk(List<LiveCategoryNode> nodes, int depth) {
      for (final node in nodes) {
        if (rows.length >= maxRows) {
          truncated = true;
          return;
        }
        final folder = node.group == null;
        if (folder) {
          folders++;
        } else {
          categories++;
        }
        rows.add(Padding(
          padding: EdgeInsets.only(left: depth * 18.0, top: folder ? 10 : 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                    folder ? Icons.folder_outlined : Icons.live_tv_outlined,
                    size: 16,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  folder
                      ? node.label
                      : LiveCategoryIcon.displayLabel(node.label),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: folder
                      ? Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w600)
                      : Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              if (folder)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 1),
                  child: Text('${node.count}',
                      style: Theme.of(context).textTheme.bodySmall),
                ),
            ],
          ),
        ));
        walk(node.children, depth + 1);
      }
    }

    walk(tree, 0);
    final small = Theme.of(context).textTheme.bodySmall;

    return AlertDialog(
      scrollable: true,
      title: Text(tr('Organised Live TV folders')),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
      // A maximum, not a fixed width: the dialog also opens on phones, where
      // the inset content area is narrower than a TV's.
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: groups.isEmpty
            ? Text(tr('No categories are cached for this playlist yet. '
                'Refresh the playlist, then preview again.'))
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      tr(
                          '{folders} folders from {categories} Live TV '
                          'categories:',
                          {'folders': '$folders', 'categories': '$categories'}),
                      style: small),
                  const SizedBox(height: 10),
                  ...rows,
                  if (truncated)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                          tr(
                              'Showing the first {n} rows; the full tree is '
                              'longer.',
                              {'n': '$maxRows'}),
                          style: small),
                    ),
                  const SizedBox(height: 12),
                  Text(
                      tr('Live TV only: Movies and Series categories are not '
                          'shown here.'),
                      style: small),
                  const SizedBox(height: 4),
                  Text(
                      tr('Preview only — nothing changes until you choose '
                          'this layout.'),
                      style: small),
                ],
              ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('Close'))),
      ],
    );
  }
}
