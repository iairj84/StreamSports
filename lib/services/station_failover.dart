import '../models/channel.dart';

/// Remembers which feeds died on this device recently, so the automatic
/// failover walk does not hand the viewer the one that just failed.
///
/// Memory only, on purpose: a failure is a fact about this session's
/// connection — a box that overheated, a provider that was down for a minute —
/// not a property of the channel. A fresh launch is a fresh try, and nothing
/// here ever writes to storage.
class StationFailures {
  StationFailures({
    DateTime Function()? now,
    this.cooldown = const Duration(minutes: 30),
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final Duration cooldown;
  final Map<String, DateTime> _until = {};

  /// Do not offer [channelId] again until [cooldown] has passed.
  void demote(String channelId) => _until[channelId] = _now().add(cooldown);

  bool isDemoted(String channelId) {
    final until = _until[channelId];
    if (until == null) return false;
    if (!until.isAfter(_now())) {
      _until.remove(channelId);
      return false;
    }
    return true;
  }

  /// A deliberate tap: the viewer asked for this feed, so it is offered.
  void clear(String channelId) => _until.remove(channelId);

  void clearAll() => _until.clear();

  /// The first candidate worth opening: not the channel playing now, allowed
  /// to play, and not demoted. Null when the list is exhausted — the caller
  /// then shows the failure instead of tuning in a circle.
  Channel? nextTarget({
    required List<Channel> candidates,
    required Channel current,
    required bool Function(Channel) usable,
  }) {
    for (final candidate in candidates) {
      if (candidate.id == current.id) continue;
      if (!usable(candidate)) continue;
      if (isDemoted(candidate.id)) continue;
      return candidate;
    }
    return null;
  }
}
