import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/storage_service.dart';

SportsGame game(String id, {String league = 'nfl'}) => SportsGame(
    id: id,
    league: sportsLeagueById(league)!,
    start: DateTime.now(),
    state: GameState.pre,
    statusText: '',
    home:
        const SportsTeam(id: 'a', name: 'A', shortName: 'A', abbreviation: 'A'),
    away: const SportsTeam(
        id: 'b', name: 'B', shortName: 'B', abbreviation: 'B'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
  });

  test('independent picker saves retain both choices without awaiting writes',
      () async {
    final a = SportsChannelPicks.load(storage);
    final b = SportsChannelPicks.load(storage);
    final first = game('one'), second = game('two');
    await Future.wait([
      a.pickForGame(first, 'p::first'),
      b.pickForGame(second, 'p::second'),
    ]);
    final saved = SportsChannelPicks.load(storage);
    expect(saved.channelIdFor(first), 'p::first');
    expect(saved.channelIdFor(second), 'p::second');
  });

  test('an older picker cannot resurrect a cleared choice', () async {
    final a = SportsChannelPicks.load(storage), first = game('one');
    await a.pickForGame(first, 'p::first');
    final stale = SportsChannelPicks.load(storage);
    await a.clearFor(first);
    await stale.pickForGame(game('two'), 'p::second');
    final saved = SportsChannelPicks.load(storage);
    expect(saved.channelIdFor(first), isNull);
    expect(saved.channelIdFor(game('two')), 'p::second');
  });

  test('team preference replaces its event choice and retains another event',
      () async {
    final first = game('one'), second = game('two');
    final a = SportsChannelPicks.load(storage);
    await a.pickForGame(first, 'p::old');
    final stale = SportsChannelPicks.load(storage);
    await a.pickForGame(second, 'p::second');
    await stale.pickForTeam(first, first.home, 'p::team');
    final saved = SportsChannelPicks.load(storage);
    expect(saved.channelIdFor(first), 'p::team');
    expect(saved.channelIdFor(second), 'p::second');
  });

  test('series preference and reset preserve unrelated saved choices',
      () async {
    final first = game('one', league: 'tennis.atp');
    final second = game('two');
    final a = SportsChannelPicks.load(storage);
    final b = SportsChannelPicks.load(storage);
    await a.pickForGame(second, 'p::second');
    await b.pickForSeries(first, 'p::tour');
    expect(SportsChannelPicks.load(storage).channelIdFor(second), 'p::second');
    await a.clearFor(first);
    final saved = SportsChannelPicks.load(storage);
    expect(saved.channelIdFor(first), isNull);
    expect(saved.channelIdFor(second), 'p::second');
  });

  test('a batch team mapping reads back per league and wins its games',
      () async {
    final picks = SportsChannelPicks.load(storage);
    await picks.setTeamFeeds({
      'nfl:a': 'p::niners',
      'nfl:b': 'p::other',
      'nba:a': 'p::blazers',
    });
    final saved = SportsChannelPicks.load(storage);
    expect(saved.feedsOf('nfl'), {'a': 'p::niners', 'b': 'p::other'});
    expect(saved.feedsOf('nba'), {'a': 'p::blazers'});
    expect(saved.feedsOf('mlb'), isEmpty);
    // A mapped side is what the fixture opens on (which side leads depends on
    // the fixture's own home/away order, not on the mapping).
    expect(saved.channelIdFor(game('one')), isIn(['p::niners', 'p::other']));
    // A team not mapped in its league has no team feed to fall back to.
    expect(saved.channelIdFor(game('other', league: 'mlb')), isNull);
    // One side mapped is enough to answer the fixture.
    final single = SportsChannelPicks.load(storage);
    final fixture = game('one');
    await single.setTeamFeeds({'nfl:${fixture.first.id}': 'p::feed'});
    expect(SportsChannelPicks.load(storage).channelIdFor(fixture), 'p::feed');
  });

  test('allFeeds lists team, series and network entries as stored', () async {
    final picks = SportsChannelPicks.load(storage);
    await picks.setTeamFeeds({
      'nfl:a': 'p::niners',
      'nba:a': 'p::blazers',
    });
    await picks.pickForSeries(game('f1', league: 'tennis.atp'), 'p::tour');
    await picks.setRedZone('p::rz');
    final saved = SportsChannelPicks.load(storage);
    expect(saved.allFeeds(), {
      'nfl:a': 'p::niners',
      'nba:a': 'p::blazers',
      'tennis.atp:*': 'p::tour',
      'redzone': 'p::rz',
    });
    // feedsOf is the per-league team view, so the series row stays out of it.
    expect(saved.feedsOf('tennis.atp'), isEmpty);
  });

  test('clearing team feeds leaves series, RedZone, game picks and rejections',
      () async {
    final picks = SportsChannelPicks.load(storage);
    final event = game('one');
    final channel = Channel(
        id: 'p::niners',
        rawId: 'niners',
        playlistId: 'p',
        name: 'San Francisco 49ers',
        group: 'NFL',
        url: 'https://example.test/niners');
    await picks.setTeamFeeds({
      'nfl:a': 'p::niners',
      'nba:a': 'p::blazers',
      'tennis.atp:*': 'p::tour',
    });
    await picks.setRedZone('p::rz');
    await picks.pickForGame(game('kept'), 'p::event');
    await picks.rejectForGame(event, channel, null);

    await picks.clearTeamFeeds({'nfl:a'});

    final saved = SportsChannelPicks.load(storage);
    expect(saved.feedsOf('nfl'), isEmpty);
    expect(saved.feedsOf('nba'), {'a': 'p::blazers'});
    expect(saved.allFeeds()['tennis.atp:*'], 'p::tour');
    expect(saved.redZoneChannelId, 'p::rz');
    expect(saved.channelIdFor(game('kept')), 'p::event');
    expect(saved.rejectedKeysFor(event), isNotEmpty);
  });

  test('clearing one league does not touch another, and an empty channel clears',
      () async {
    final picks = SportsChannelPicks.load(storage);
    await picks.setTeamFeeds({'nfl:a': 'p::niners', 'nba:a': 'p::blazers'});
    await picks.setTeamFeeds({'nfl:a': ''});
    expect(SportsChannelPicks.load(storage).feedsOf('nfl'), isEmpty);
    expect(SportsChannelPicks.load(storage).feedsOf('nba'),
        {'a': 'p::blazers'});

    await picks.clearTeamFeeds({'nba:a', 'mlb:z'});
    final saved = SportsChannelPicks.load(storage);
    expect(saved.allFeeds(), isEmpty);
  });

  test('an older instance cannot discard a newer batch mapping', () async {
    final fresh = SportsChannelPicks.load(storage);
    final stale = SportsChannelPicks.load(storage);
    await fresh.setTeamFeeds({'nba:a': 'p::blazers'});
    await stale.setTeamFeeds({'nfl:a': 'p::niners'});
    final saved = SportsChannelPicks.load(storage);
    expect(saved.feedsOf('nba'), {'a': 'p::blazers'});
    expect(saved.feedsOf('nfl'), {'a': 'p::niners'});
  });

  test('legacy network preference does not overwrite newer event choices',
      () async {
    final a = SportsChannelPicks.load(storage);
    final b = SportsChannelPicks.load(storage);
    final first = game('one');
    await a.pickForGame(first, 'p::first');
    await b.setRedZone('p::network');
    expect(SportsChannelPicks.load(storage).channelIdFor(first), 'p::first');
    await a.setRedZone(null);
    final saved = SportsChannelPicks.load(storage);
    expect(saved.redZoneChannelId, isNull);
    expect(saved.channelIdFor(first), 'p::first');
  });
}
