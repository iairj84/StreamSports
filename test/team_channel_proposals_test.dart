import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/team_channel_proposals.dart';

final _nfl = sportsLeagueById('nfl')!;

const _niners = SportsTeam(
    id: 'sf',
    name: 'San Francisco 49ers',
    shortName: '49ers',
    abbreviation: 'SFO');

const _seahawks = SportsTeam(
    id: 'sea',
    name: 'Seattle Seahawks',
    shortName: 'Seahawks',
    abbreviation: 'SEA');

Channel channel(String name,
        {String playlist = 'p1',
        String group = 'NFL Team Channels',
        String? id}) =>
    Channel(
        id: id ?? '$playlist::$name',
        rawId: name,
        playlistId: playlist,
        name: name,
        group: group,
        url: 'https://example.test/${playlist}_$name');

/// The channel proposed for [team], or null.
Channel? proposed(SportsTeam team, List<Channel> channels,
    {String? preferred,
    Set<String> excluded = const {},
    Map<String, String> playlistNames = const {}}) {
  final rows = proposeTeamChannels(
      league: _nfl,
      teams: const [_niners, _seahawks],
      channels: channels,
      preferredPlaylistId: preferred,
      excludedPlaylistIds: excluded,
      playlistNames: playlistNames);
  return rows.where((row) => row.team.id == team.id).firstOrNull?.channel;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a channel named for the team is proposed', () {
    for (final name in const [
      'San Francisco 49ers',
      'San Francisco 49ers HD',
      'San Francisco 49ers VIP',
      'San Francisco 49ers Backup 1',
      'SPT | San Francisco 49ers',
      'San Francisco 49ers 24/7',
    ]) {
      test('"$name"', () {
        expect(proposed(_niners, [channel(name)])?.name, name);
      });
    }

    test('the matched phrase is reported for the review row', () {
      final rows = proposeTeamChannels(
          league: _nfl,
          teams: const [_niners],
          channels: [channel('San Francisco 49ers VIP')]);
      expect(rows.single.phrase, 'san francisco 49ers');
    });

    test('a live, plus or feed suffix is a different feed, not the team', () {
      for (final name in const [
        'San Francisco 49ers Live',
        'San Francisco 49ers Plus',
        'San Francisco 49ers Feed',
        'San Francisco 49ers HD Live',
      ]) {
        expect(proposed(_niners, [channel(name)]), isNull, reason: name);
      }
    });

    test('the nickname alone is enough when the category names the league', () {
      expect(proposed(_niners, [channel('49ers')])?.name, '49ers');
      expect(proposed(_niners, [channel('49ers', group: 'Live')]), isNull);
      expect(
          proposed(
              _niners, [channel('49ers', group: 'Live', playlist: 'p7')],
              playlistNames: const {'p7': 'Provider NFL'}),
          isNotNull);
    });
  });

  group('talk and highlight channels are never proposed', () {
    for (final name in const [
      '49ers Talk',
      'Niners Rewind',
      'San Francisco 49ers vs Seattle Seahawks',
      '49ers Postgame Live',
      'San Francisco 49ers Pre/Post',
    ]) {
      test('"$name"', () {
        expect(proposed(_niners, [channel(name)]), isNull);
      });
    }

    test('decorations are dropped from the end only, at most twice', () {
      // Two is the bound: a number and a word.
      expect(proposed(_niners, [channel('San Francisco 49ers Backup 2')]),
          isNotNull);
      // A third decoration is past the bound, so the row is left for search.
      expect(proposed(_niners, [channel('San Francisco 49ers Backup VIP 2')]),
          isNull);
      // A talk word is not decoration, however many real decorations follow.
      expect(proposed(_niners, [channel('San Francisco 49ers Talk VIP')]),
          isNull);
    });
  });

  group('duplicates collapse to one channel per team', () {
    test('the preferred playlist wins', () {
      final picked = proposed(_niners, [
        channel('San Francisco 49ers', playlist: 'p2'),
        channel('San Francisco 49ers HD', playlist: 'p1'),
      ], preferred: 'p1');
      expect(picked?.playlistId, 'p1');
    });

    test('a non-SD copy beats SD in the same playlist', () {
      final picked = proposed(_niners, [
        channel('San Francisco 49ers SD'),
        channel('San Francisco 49ers', id: 'p1::plain'),
      ]);
      expect(picked?.id, 'p1::plain');
    });

    test('provider order breaks a remaining tie', () {
      final picked = proposed(_niners, [
        channel('San Francisco 49ers', id: 'p1::first'),
        channel('San Francisco 49ers', id: 'p1::second'),
      ]);
      expect(picked?.id, 'p1::first');
    });
  });

  test('excluded playlists are never proposed from', () {
    expect(
        proposed(_niners, [channel('San Francisco 49ers', playlist: 'p9')],
            excluded: {'p9'}),
        isNull);
  });

  test('a team with no matching channel has no proposal', () {
    final rows = proposeTeamChannels(
        league: _nfl,
        teams: const [_niners, _seahawks],
        channels: [channel('San Francisco 49ers')]);
    expect(rows.map((row) => row.team.id), ['sf']);
  });

  test('team namesakes in one league need the category', () {
    // Same single-word phrase, no league evidence: neither team claims it.
    final rows = proposeTeamChannels(
        league: _nfl,
        teams: const [_niners],
        channels: [channel('49ers', group: 'Sports', playlist: 'p3')]);
    expect(rows, isEmpty);
  });
}
