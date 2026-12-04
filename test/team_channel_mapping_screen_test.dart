import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/screens/sports_team_mapping_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/sports_channel_matcher.dart';
import 'package:nox_iptv/services/sports_standings_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';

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

class _FakeStandings extends SportsStandingsService {
  _FakeStandings(this.teams);
  final List<SportsTeam> teams;
  int calls = 0;

  @override
  Future<LeagueStandings> teamDirectory(SportsLeague league,
      {bool refresh = false}) async {
    calls++;
    return LeagueStandings(
        directory: true,
        tables: [
          StandingTable('Teams', [for (final team in teams) StandingTeam(team, const {}, null)])
        ]);
  }
}

Channel _channel(String id, String name) => Channel(
    id: id,
    rawId: id,
    playlistId: 'p',
    name: name,
    group: 'NFL Team Channels',
    url: 'https://example.test/$id');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storage;
  late AppPreferences prefs;
  late _FakeStandings standings;
  late List<Channel> channels;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    standings = _FakeStandings(const [_niners, _seahawks]);
    channels = [
      _channel('p::niners', 'San Francisco 49ers'),
      _channel('p::seahawks', 'Seattle Seahawks'),
      _channel('p::alt', 'NFL Sunday Ticket 4'),
    ];
  });

  Future<void> open(WidgetTester tester, {bool league = true}) async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StorageService>.value(value: storage),
        ChangeNotifierProvider<AppPreferences>.value(value: prefs),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => SportsTeamMappingScreen(
                        standings: standings,
                        leagues: [_nfl],
                        channels: channels))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (!league) return;
    await tester.tap(find.text('NFL'));
    await tester.pumpAndSettle();
  }

  Future<void> seed(WidgetTester tester, Map<String, String> teams,
      {Map<String, Object?> extra = const {}}) async {
    await storage
        .setSportsChannelPicks(jsonEncode({'teams': teams, ...extra}));
    // Seattle is deliberately unnamed: the saved section has to learn rosters.
    await storage.setSportsTeamNames({
      'nfl|sf': 'San Francisco 49ers',
      'nba|bos': 'Boston Celtics',
    });
  }

  Finder clearOn(String row) => find.descendant(
      of: find.widgetWithText(ListTile, row), matching: find.text('Clear'));

  /// A league's saved rows are collapsed behind its header by default.
  Future<void> expand(WidgetTester tester, String league) async {
    await tester.tap(find.text('$league team channels'));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> saved() =>
      jsonDecode(storage.getSportsChannelPicks() ?? '{}') as Map<String, dynamic>;
  Map<String, dynamic> savedTeams() =>
      (saved()['teams'] as Map<String, dynamic>?) ?? const {};

  testWidgets('a league opens with one proposal per team', (tester) async {
    await open(tester);
    expect(find.text('San Francisco 49ers'), findsWidgets);
    expect(find.text('Seattle Seahawks'), findsWidgets);
    expect(find.text('Apply all'), findsOneWidget);
    // Already mapped count is read from the picks, not invented.
    expect(find.textContaining('teams mapped'), findsOneWidget);
  });

  testWidgets('Apply all writes the league in one pass and closes',
      (tester) async {
    await storage.setSportsTeamNames({'nba|bos': 'Boston Celtics'});
    await open(tester);
    await tester.tap(find.text('Apply all'));
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nfl:sf': 'p::niners', 'nfl:sea': 'p::seahawks'});
    // Names are kept beside the picks, so the saved list can name its teams -
    // and the league already on file is not dropped by the write.
    expect(storage.getSportsTeamNames()['nfl|sf'], 'San Francisco 49ers');
    expect(storage.getSportsTeamNames()['nba|bos'], 'Boston Celtics');
    // The screen popped: the host page is back.
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('Skip leaves that team out of the apply', (tester) async {
    await open(tester);
    await tester.tap(find.text('Skip').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply all'));
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nfl:sf': 'p::niners'});
  });

  testWidgets('Change replaces the proposal through channel search',
      (tester) async {
    await open(tester);
    await tester.tap(find.text('Change').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Sunday Ticket');
    await tester.pumpAndSettle();
    await tester.tap(find.text('NFL Sunday Ticket 4').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply all'));
    await tester.pumpAndSettle();

    expect(savedTeams()['nfl:sf'], 'p::alt');
  });

  testWidgets('Back without applying writes nothing', (tester) async {
    await open(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(storage.getSportsChannelPicks(), isNull);
    expect(saved()['teams'], isNull);
  });

  testWidgets('a saved mapping with no stored name borrows the roster\'s',
      (tester) async {
    await seed(tester, {'nfl:sea': 'p::alt'});
    await open(tester, league: false);
    await expand(tester, 'NFL');

    expect(find.text('Seattle Seahawks'), findsOneWidget,
        reason: 'the row reads a name, not "SEA"');
    expect(storage.getSportsTeamNames()['nfl|sea'], 'Seattle Seahawks');
  });

  testWidgets('a saved league lists its teams and clears one row',
      (tester) async {
    await seed(tester, {'nfl:sf': 'p::alt', 'nfl:sea': 'p::alt'});
    await open(tester, league: false);

    expect(find.text('Saved mappings'), findsOneWidget);
    await expand(tester, 'NFL');
    expect(find.text('San Francisco 49ers'), findsOneWidget);
    await tester.tap(clearOn('San Francisco 49ers'));
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nfl:sea': 'p::alt'});
    expect(find.text('San Francisco 49ers'), findsNothing);
  });

  testWidgets('Clear league removes that league only', (tester) async {
    await seed(tester, {
      'nfl:sf': 'p::alt',
      'nfl:sea': 'p::alt',
      'nba:bos': 'p::alt',
    });
    await open(tester, league: false);

    await tester.tap(find.text('Clear league').first);
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nba:bos': 'p::alt'});
    await expand(tester, 'NBA');
    expect(find.text('Boston Celtics'), findsOneWidget);
  });

  testWidgets('Clear all confirms, then removes teams, series and RedZone',
      (tester) async {
    // Live values: load drops events older than a week and lapsed rejections.
    final now = DateTime.now().millisecondsSinceEpoch;
    await seed(tester, {
      'nfl:sf': 'p::alt',
      'nfl:*': 'p::alt',
      SportsChannelPicks.redZoneKey: 'p::alt',
    }, extra: {
      'events': {
        'e1': {'c': 'p::alt', 't': now}
      },
      'rejected': {
        'e1:1': {'p::niners': now + 3600000}
      },
    });
    await open(tester, league: false);

    await tester.tap(find.text('Clear all'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Clear 1 team channel, 1 series channel, NFL RedZone?')),
        findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('Clear')));
    await tester.pumpAndSettle();

    expect(savedTeams(), isEmpty);
    // Game picks and this TV's rejections are not the mapping list.
    expect(saved()['events'], {
      'e1': {'c': 'p::alt', 't': now}
    });
    expect(saved()['rejected'], {
      'e1:1': {'p::niners': now + 3600000}
    });
  });

  testWidgets('cancelling Clear all keeps every mapping', (tester) async {
    await seed(tester, {'nfl:sf': 'p::alt', 'nfl:*': 'p::alt'});
    await open(tester, league: false);

    await tester.tap(find.text('Clear all'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('Cancel')));
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nfl:sf': 'p::alt', 'nfl:*': 'p::alt'});
  });

  testWidgets('a mapping to a channel no longer in the list says so',
      (tester) async {
    await seed(tester, {'nfl:sf': 'p::gone'});
    await open(tester, league: false);
    await expand(tester, 'NFL');

    expect(find.text('Channel missing'), findsOneWidget);
    await tester.tap(clearOn('San Francisco 49ers'));
    await tester.pumpAndSettle();
    expect(savedTeams(), isEmpty);
  });

  testWidgets('a league already mapped shows what the picks say', (tester) async {
    await storage.setSportsChannelPicks(
        jsonEncode({'teams': {'nfl:sf': 'p::alt'}}));
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<StorageService>.value(value: storage),
        ChangeNotifierProvider<AppPreferences>.value(value: prefs),
      ],
      child: MaterialApp(
          home: SportsTeamMappingScreen(
              standings: standings, leagues: [_nfl], channels: channels)),
    ));
    await tester.pumpAndSettle();
    // Chooser counts the saved entry before the league is opened.
    expect(find.text('1 mapped'), findsOneWidget);
    await tester.tap(find.text('NFL'));
    await tester.pumpAndSettle();
    expect(find.text('NFL Sunday Ticket 4'), findsOneWidget);
    expect(AppConstants.keySportsChannelPicks, 'vesper_sports_channel_picks');
  });
}
