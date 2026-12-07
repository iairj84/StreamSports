import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/services/phone_pairing_service.dart';

void main() {
  Map<String, Object?> payload(Object? teams) => {
        'mode': 'setup',
        'playlist': {'mode': 'm3u', 'm3u': 'http://example.invalid/list.m3u'},
        'settings': {'clock24': 'true'},
        'teams': teams,
      };

  test('a setup payload carries the teams the phone picked', () {
    final result = PairingResult.fromJson(payload([
      {'l': 'nfl', 't': '21', 'n': 'Seattle Seahawks'},
      {'l': 'nba', 't': '13', 'n': 'Los Angeles Lakers'},
    ]));

    expect(result, isNotNull);
    expect(result!.followedTeams.map((t) => t.team), ['21', '13']);
    expect(result.followedTeams.first.league, 'nfl');
    expect(result.followedTeams.first.name, 'Seattle Seahawks');
  });

  test('a payload without teams follows nobody', () {
    final result = PairingResult.fromJson({
      'mode': 'setup',
      'playlist': {'mode': 'm3u', 'm3u': 'http://example.invalid/list.m3u'},
    });

    expect(result, isNotNull);
    expect(result!.followedTeams, isEmpty);
  });

  test('malformed, oversized and repeated entries are dropped', () {
    final result = PairingResult.fromJson(payload([
      {'l': 'nfl', 't': '', 'n': 'No id'},
      {'l': 'nfl', 't': '1'},
      'not a map',
      {'l': 'x' * 61, 't': '2', 'n': 'League id too long'},
      {'l': 'nfl', 't': '3', 'n': 'Good one'},
      {'l': 'nfl', 't': '3', 'n': 'Same team again'},
    ]));

    expect(result!.followedTeams.map((t) => t.team), ['3']);
  });

  test('only a list of teams is read; anything else is ignored', () {
    expect(PairingResult.fromJson(payload('nfl'))!.followedTeams, isEmpty);
    expect(PairingResult.fromJson(payload({'l': 'nfl'}))!.followedTeams,
        isEmpty);
  });

  test('the page gets its team list only when there is one', () {
    const page =
        '<html><head><title>t</title></head><body><p>form</p></body></html>';

    expect(PhonePairingSession.pageWithTeams(page, null), page);
    expect(PhonePairingSession.pageWithTeams(page, ''), page);
    expect(
        PhonePairingSession.pageWithTeams(page, '[]'),
        '<html><head><script>window.SS_TEAMS=[];</script><title>t</title>'
        '</head><body><p>form</p></body></html>');
    // Still ahead of the page's own script when there is no head element.
    expect(PhonePairingSession.pageWithTeams('<body><p>form</p></body>', '[]'),
        '<body><p>form</p><script>window.SS_TEAMS=[];</script></body>');
    expect(PhonePairingSession.pageWithTeams('<p>no body</p>', '[]'),
        '<p>no body</p>');
  });
}
