import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_match_inputs.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// Phase 2, Task 3: a mapped team feed is the viewer's standing answer, so the
/// fixture is emitted as `MatchReason.teamFeed` without name-group or guide
/// scoring. A rejection and a channel that has left the playlists both fall
/// back to ordinary matching.
class _Guide extends EpgService {
  _Guide(super.storage);

  @override
  Future<List<EpgProgram>> findProgrammesByTitle(
          DateTime from, DateTime to, List<String> terms,
          {List<String>? channelIds}) async =>
      const [];

  @override
  Future<List<EpgProgram>> findSportsProgrammesForChannels(
          List<String> ids, DateTime from, DateTime to) async =>
      const [];

  @override
  EpgProgram? getCurrentProgram(String id) => null;

  @override
  EpgProgram? getNextProgram(String id) => null;
}

class _Picks
    implements SportsMatchPicks, SportsMatchTeamFeeds, SportsMatchRejections {
  _Picks(
      {this.teamPicks = const {},
      this.rejections = const {}});

  final Map<String, String> teamPicks;
  final Map<String, Set<String>> rejections;

  @override
  String? channelIdFor(SportsGame game) => null;

  @override
  String? teamFeedFor(SportsGame game, SportsTeam team) =>
      teamPicks[SportsChannelPicks.teamKey(game, team)];

  @override
  int get decisionsRevision => 0;

  @override
  Set<String> rejectedKeysFor(SportsGame game) =>
      rejections[SportsChannelPicks.eventKey(game)] ?? const {};
}

final _now = DateTime.now();

SportsGame _game() => SportsGame(
    id: 'feed',
    league: sportsLeagueById('nhl')!,
    start: _now.subtract(const Duration(hours: 1)),
    state: GameState.live,
    statusText: 'Live',
    home: const SportsTeam(
        id: 'bos', name: 'Boston Bruins', shortName: 'Bruins', abbreviation: ''),
    away: const SportsTeam(
        id: 'tor',
        name: 'Toronto Maple Leafs',
        shortName: 'Maple Leafs',
        abbreviation: ''));

Channel _channel(String id, String name) => Channel(
    id: 'test::$id',
    rawId: id,
    playlistId: 'test',
    name: name,
    group: 'NHL',
    url: 'https://example.invalid/never-opened');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Guide guide;
  late SportsChannelMatcher matcher;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    guide = _Guide(storage);
    matcher = SportsChannelMatcher(guide);
  });
  tearDown(() => guide.dispose());

  Future<List<ChannelMatch>> match(_Picks picks,
      {List<Channel>? channels}) async {
    final game = _game();
    await matcher.prepare(channels ??
        [
          // Names both sides, so ordinary matching would score it high.
          _channel('named', 'NHL: Boston Bruins at Toronto Maple Leafs'),
          _channel('feed', 'Niners TV'),
          _channel('leafs', 'Leafs TV'),
        ]);
    return (await matcher.matchDay([game], picks, limit: 20))[
        SportsChannelPicks.eventKey(game)]!;
  }

  test('a mapped feed is emitted without scoring the fixture', () async {
    final rows = await match(_Picks(teamPicks: {'nhl:bos': 'test::feed'}));

    expect(rows.map((m) => m.channel.rawId), ['feed']);
    expect(rows.single.reason, MatchReason.teamFeed);
    expect(rows.single.detail, 'Boston Bruins');
    expect(rows.single.isConfident, isTrue);
    // The fixture is not scored, so the channel that names both sides never
    // becomes a candidate underneath the mapping.
    expect(rows.map((m) => m.channel.rawId), isNot(contains('named')));
  });

  test('both mapped sides emit their feeds, home first', () async {
    final rows = await match(_Picks(
        teamPicks: {'nhl:tor': 'test::leafs', 'nhl:bos': 'test::feed'}));

    expect(rows.map((m) => m.channel.rawId).toList(), ['feed', 'leafs']);
    expect(rows.map((m) => m.reason).toSet(), {MatchReason.teamFeed});
  });

  test('a rejection of the mapped channel falls back to ordinary matching',
      () async {
    final game = _game();
    final rows = await match(_Picks(
        teamPicks: {'nhl:bos': 'test::feed'},
        rejections: {
          SportsChannelPicks.eventKey(game): {
            sportsRejectionKey('test::feed', null)
          }
        }));

    expect(rows.map((m) => m.channel.rawId), isNot(contains('feed')));
    expect(rows.map((m) => m.channel.rawId), contains('named'),
        reason: 'the name match still runs when the mapping is rejected');
  });

  test('a mapping to a channel that has gone falls back to matching', () async {
    final rows = await match(_Picks(teamPicks: {'nhl:bos': 'test::gone'}));

    expect(rows.map((m) => m.channel.rawId), contains('named'));
    expect(rows.every((m) => m.reason != MatchReason.teamFeed), isTrue);
  });
}
