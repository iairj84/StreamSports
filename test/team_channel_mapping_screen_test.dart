import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/screens/sports_team_mapping_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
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

  Future<void> open(WidgetTester tester) async {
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
    await tester.tap(find.text('NFL'));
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
    await open(tester);
    await tester.tap(find.text('Apply all'));
    await tester.pumpAndSettle();

    expect(savedTeams(), {'nfl:sf': 'p::niners', 'nfl:sea': 'p::seahawks'});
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
