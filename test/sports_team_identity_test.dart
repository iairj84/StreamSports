import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/services/sports_follows.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// `sports_team_names` / `sports_team_logos` have two writers: Sports follows,
/// which knows the teams the viewer follows, and the Team mapping screen, which
/// knows a whole league it applied. Each used to write only its own view, so
/// whichever saved second erased the other and the mapping screen's saved rows
/// fell back to raw team ids.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<StorageService> storage() async {
    SharedPreferences.setMockInitialValues({});
    final service = StorageService();
    await service.init();
    return service;
  }

  test('a follow save keeps the names a mapping wrote', () async {
    final store = await storage();
    final follows = SportsFollows.load(store);

    // What the mapping screen writes after applying an NBA league.
    await store.mergeSportsTeamNames({'nba|17': 'Brooklyn Nets'});
    await store.mergeSportsTeamLogos(
        {'nba|17': 'https://example.test/brooklyn.png'});

    // A follow the viewer adds afterwards saves its own copy of the map.
    await follows.follow('nfl', 'ne', name: 'New England Patriots');

    expect(store.getSportsTeamNames(), {
      'nba|17': 'Brooklyn Nets',
      'nfl|ne': 'New England Patriots',
    });
    expect(store.getSportsTeamLogos()['nba|17'],
        'https://example.test/brooklyn.png');
  });

  test('a mapping save keeps the names follows wrote', () async {
    final store = await storage();
    final follows = SportsFollows.load(store);
    await follows.follow('nfl', 'ne', name: 'New England Patriots');

    await store.mergeSportsTeamNames({'nba|17': 'Brooklyn Nets'});

    expect(store.getSportsTeamNames(), {
      'nfl|ne': 'New England Patriots',
      'nba|17': 'Brooklyn Nets',
    });
  });

  test('an unfollow no longer forgets the identity', () async {
    final store = await storage();
    final follows = SportsFollows.load(store);
    await follows.follow('nba', '17', name: 'Brooklyn Nets');
    await follows.unfollow('nba', '17');

    // Names are a shared cache: the mapping screen may still hold rows for this
    // team, and dropping the name would put its id back on screen.
    expect(store.getSportsTeamNames()['nba|17'], 'Brooklyn Nets');
    expect(store.getSportsFollowedTeams(), isEmpty);
  });
}
