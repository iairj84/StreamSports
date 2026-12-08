import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/sports_feed_queue.dart';

Channel feed(String id) => Channel(
    id: id,
    rawId: id,
    playlistId: 'playlist',
    name: id,
    group: 'Sports',
    url: 'http://example.test/$id');

void main() {
  test('the next recommended feed is the one ranked after the current one', () {
    final queue = SportsFeedQueue();
    queue.set([feed('a'), feed('b'), feed('c')]);

    expect(queue.after(feed('a')).map((c) => c.id), ['b', 'c']);
    expect(queue.after(feed('b')).map((c) => c.id), ['c']);
    // Nothing is recommended after the last one: the card is the honest end.
    expect(queue.after(feed('c')), isEmpty);
  });

  test('a channel that is not in the hub list is never retuned', () {
    final queue = SportsFeedQueue();
    queue.set([feed('a'), feed('b')]);

    // A Live TV channel can never be moved to a sports feed by a queue it was
    // never part of.
    expect(queue.after(feed('live-tv')), isEmpty);

    queue.clear();
    expect(queue.after(feed('a')), isEmpty);
    expect(queue.feeds, isEmpty);
  });
}
