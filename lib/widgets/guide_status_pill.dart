import 'package:flutter/material.dart';

/// "Updating TV guide…" while a refresh runs.
///
/// A refresh keeps the listings already on screen and swaps them in when it
/// finishes, so without this a slow download and a guide that stopped updating
/// look exactly the same. It sits in the guide ruler's corner and draws nothing
/// when no refresh is running, which keeps the phone layout unchanged.
class GuideStatusPill extends StatelessWidget {
  const GuideStatusPill({super.key, required this.label});

  /// The status to show, or null when nothing is refreshing. Already
  /// translated by the caller (see `EpgService.guideRefreshLabel`).
  final String? label;

  @override
  Widget build(BuildContext context) {
    final text = label;
    if (text == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('guide-status-pill'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: .18),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
            width: 10,
            height: 10,
            child: CircularProgressIndicator(
                strokeWidth: 1.5, color: scheme.primary)),
        const SizedBox(width: 6),
        Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
      ]),
    );
  }
}
