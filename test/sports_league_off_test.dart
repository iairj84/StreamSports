import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/sports_league_manager_screen.dart';
import 'package:nox_iptv/services/sports_follows.dart';
import 'package:nox_iptv/services/sports_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sports_panel_test.dart' as harness;

const echl = 'guide.echl', whl = 'guide.whl';
const echlClub = 'guide.echl|echl:5', whlClub = 'guide.whl|whl:3';

Finder label(String value) =>
    find.byWidgetPredicate((widget) => widget is Text && widget.data == value);

/// The league list is long and builds only visible rows: search first.
Future<void> search(WidgetTester tester, String text) async {
  final finder = find.byKey(const ValueKey('league-manager-search'));
  final field = tester.widget<TextField>(finder);
  field.focusNode!.requestFocus();
  await tester.pump();
  if (field.readOnly) {
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }
  await tester.enterText(finder, text);
  await tester.pumpAndSettle();
}

Future<StorageService> storageWith({
  required List<String> shown,
  List<String> teams = const [],
  List<String> off = const [],
}) async {
  final storage = StorageService();
  await storage.init();
  await storage.setSportsLeagues(shown);
  await storage.setSportsFollowedTeams(teams);
  await storage.setSportsOffLeagues(off);
  return storage;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a league switched off stays off while its clubs stay followed',
      () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await storageWith(
        shown: ['nhl', echl, whl], teams: [echlClub, whlClub]);
    expect(savedSportsLeagues(storage).map((l) => l.id),
        containsAll(<String>[echl, whl]));

    // The viewer unselects both leagues; their clubs are still followed.
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsOffLeagues([echl, whl]);

    final shownAfter = savedSportsLeagues(storage).map((l) => l.id).toList();
    expect(shownAfter, isNot(contains(echl)), reason: 'ECHL came back');
    expect(shownAfter, isNot(contains(whl)), reason: 'WHL came back');
    // Nothing of the league is lost: the clubs are still saved for later.
    expect(storage.getSportsFollowedTeams(), [echlClub, whlClub]);
  });

  test('a followed club does not lift a league switch that says off', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await storageWith(shown: ['nhl'], teams: [echlClub]);

    // Never switched off: the club brings its competition to the shelf.
    expect(savedSportsLeagues(storage).map((l) => l.id), contains(echl));

    // Switched off: the switch wins over the club, again and again.
    await storage.setSportsOffLeagues([echl]);
    expect(savedSportsLeagues(storage).map((l) => l.id), isNot(contains(echl)));
    expect(savedSportsLeagues(storage).map((l) => l.id), isNot(contains(echl)));

    // Turning the league back on shows it, with the club still followed.
    await storage.setSportsOffLeagues([]);
    await storage.setSportsLeagues(['nhl', echl]);
    expect(savedSportsLeagues(storage).map((l) => l.id), contains(echl));
    expect(storage.getSportsFollowedTeams(), [echlClub]);
  });

  test('the off state survives a restart', () async {
    SharedPreferences.setMockInitialValues({});
    await storageWith(shown: ['nhl'], teams: [echlClub], off: [echl, whl]);

    // A fresh service reads the same stored preferences, as at app start.
    final restarted = StorageService();
    await restarted.init();
    expect(restarted.getSportsOffLeagues(), containsAll(<String>[echl, whl]));
    final shown = savedSportsLeagues(restarted).map((l) => l.id);
    expect(shown, contains('nhl'));
    expect(shown, isNot(contains(echl)));
    expect(shown, isNot(contains(whl)));
  });

  test('unfollowing the last club leaves its league switch alone', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await storageWith(shown: ['nhl', echl], teams: [echlClub]);
    final follows = SportsFollows.load(storage);

    await follows.unfollow(echl, 'echl:5');

    expect(follows.isEmpty, isTrue);
    expect(storage.getSportsFollowedTeams(), isEmpty);
    expect(storage.getSportsOffLeagues(), isEmpty,
        reason: 'a club unfollow must not write the league switch');
    expect(savedSportsLeagues(storage).map((l) => l.id), contains(echl));
  });

  test('removing a league drops its clubs and no one else', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await storageWith(
        shown: ['nhl', echl, whl], teams: [echlClub, whlClub, 'nhl|1']);
    final follows = SportsFollows.load(storage);

    expect(await follows.unfollowLeague(echl), 1);
    expect(storage.getSportsFollowedTeams(), [whlClub, 'nhl|1']);
    expect(follows.isFollowed(echl, 'echl:5'), isFalse);
    expect(await follows.unfollowLeague(echl), 0);
    expect(storage.getSportsFollowedTeams(), [whlClub, 'nhl|1']);
  });

  testWidgets('unselecting in the League manager keeps the league off',
      (tester) async {
    harness.viewport(tester, const Size(1280, 720));
    final (storage, prefs) = await harness.preferences(false);
    addTearDown(prefs.dispose);
    await storage.setSportsLeagues(['nhl', echl]);
    await storage.setSportsFollowedTeams([echlClub]);

    await tester.pumpWidget(harness.app(
        storage, prefs, const SportsLeagueManagerScreen(embedded: true)));
    await tester.pumpAndSettle();

    await search(tester, 'ECHL');
    await tester.tap(label('ECHL'));
    await tester.pumpAndSettle();

    expect(savedSportsLeagues(storage).map((l) => l.id), isNot(contains(echl)));
    expect(storage.getSportsOffLeagues(), contains(echl));
    expect(storage.getSportsFollowedTeams(), [echlClub],
        reason: 'the clubs stay saved for when the league returns');

    // Reopening the screen reads the stored switch, not the followed club.
    await tester.pumpWidget(harness.app(storage, prefs, const SizedBox()));
    await tester.pumpWidget(harness.app(
        storage, prefs, const SportsLeagueManagerScreen(embedded: true)));
    await tester.pumpAndSettle();
    expect(savedSportsLeagues(storage).map((l) => l.id), isNot(contains(echl)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Remove league turns the league off and drops its clubs',
      (tester) async {
    harness.viewport(tester, const Size(1280, 720));
    final (storage, prefs) = await harness.preferences(false);
    addTearDown(prefs.dispose);
    await storage.setSportsLeagues(['nhl', echl]);
    await storage.setSportsFollowedTeams([echlClub]);
    await storage.mergeSportsTeamNames({echlClub: 'Kalamazoo Wings'});

    await tester.pumpWidget(harness.app(
        storage, prefs, const SportsLeagueManagerScreen(embedded: true)));
    await tester.pumpAndSettle();

    await search(tester, 'ECHL');
    await tester.longPress(label('ECHL'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remove-league')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remove-league')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-remove-league')));
    await tester.pumpAndSettle();

    expect(savedSportsLeagues(storage).map((l) => l.id), isNot(contains(echl)));
    expect(storage.getSportsOffLeagues(), contains(echl));
    expect(storage.getSportsFollowedTeams(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Teams tab hides the clubs of a league that is off',
      (tester) async {
    harness.viewport(tester, const Size(1280, 720));
    final (storage, prefs) = await harness.preferences(false);
    addTearDown(prefs.dispose);
    await storage.setSportsLeagues(['nhl']);
    await storage.setSportsFollowedTeams([echlClub]);
    await storage.setSportsOffLeagues([echl]);
    await storage.mergeSportsTeamNames({echlClub: 'Kalamazoo Wings'});

    await tester.pumpWidget(harness.app(
        storage, prefs, const SportsLeagueManagerScreen(embedded: true)));
    await tester.pumpAndSettle();
    await tester.tap(label('Teams'));
    await tester.pumpAndSettle();

    expect(label('Kalamazoo Wings'), findsNothing);
    expect(find.textContaining('1 hidden'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
