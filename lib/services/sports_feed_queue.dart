import '../models/channel.dart';

/// The ordered feeds the sports hub ranked for the game the viewer started, so
/// a feed that turns out dead can move to the next one in that list instead of
/// stopping on a card.
///
/// Session-only, and only ever consulted for a channel that is itself in the
/// list: a channel chosen from the Live TV list can never be retuned to a
/// sports feed by a queue it was never part of.
class SportsFeedQueue {
  SportsFeedQueue();

  /// The instance the hub writes and the player reads.
  static final SportsFeedQueue shared = SportsFeedQueue();

  List<Channel> _feeds = const <Channel>[];

  /// Replaces the queue with the feeds for a newly started game, in the hub's
  /// own order (best first).
  void set(List<Channel> feeds) =>
      _feeds = List<Channel>.unmodifiable(feeds);

  /// Forget the game — nothing is playing from the hub any more.
  void clear() => _feeds = const <Channel>[];

  /// The feeds ranked after [channel], best first, or empty when [channel] was
  /// not one of them.
  List<Channel> after(Channel channel) {
    final index = _feeds.indexWhere((feed) => feed.id == channel.id);
    if (index < 0) return const <Channel>[];
    return _feeds.sublist(index + 1);
  }

  /// The whole queue, for tests and diagnostics.
  List<Channel> get feeds => _feeds;
}
