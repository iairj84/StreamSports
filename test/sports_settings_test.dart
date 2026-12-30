import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/screens/settings/sports_settings_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings > Sports writes the same storage keys the hub writes, so these
/// cases check the keys rather than the screen's own state: that is what the
/// hub reads back.
void main() {
  late StorageService storage;
  late AppPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
  });

  tearDown(() => prefs.dispose());

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider<StorageService>.value(value: storage),
      ChangeNotifierProvider<AppPreferences>.value(value: prefs),
    ], child: const MaterialApp(home: SportsSettingsScreen())));
    await tester.pumpAndSettle();
  }

  Future<void> flip(WidgetTester tester, String key) async {
    final tile = find.byKey(ValueKey(key));
    await tester.ensureVisible(tile);
    await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
  }

  testWidgets('the hub switch hides the hub and nothing else', (tester) async {
    await open(tester);

    await flip(tester, 'sports-hub-switch');

    expect(prefs.hideSports, isTrue);
    expect(storage.getHideSports(), isTrue);

    await flip(tester, 'sports-hub-switch');
    expect(prefs.hideSports, isFalse);
    expect(storage.getHideSports(), isFalse);
  });

  testWidgets('the score and odds switches write the hub keys', (tester) async {
    await open(tester);

    await flip(tester, 'sports-scores-switch');
    expect(storage.getSportsHideScores(), isTrue);

    await flip(tester, 'sports-my-teams-scores-switch');
    expect(storage.getSportsHideMyTeamsScores(), isTrue);

    // Betting lines start on, so the first tap turns them off.
    expect(storage.getSportsShowOdds(), isTrue);
    await flip(tester, 'sports-odds-switch');
    expect(storage.getSportsShowOdds(), isFalse);
  });

  testWidgets('kickoff reminders start on and write their own key',
      (tester) async {
    await open(tester);

    expect(storage.getSportsKickoffReminders(), isTrue);
    await flip(tester, 'sports-kickoff-reminders-switch');
    expect(storage.getSportsKickoffReminders(), isFalse);
    await flip(tester, 'sports-kickoff-reminders-switch');
    expect(storage.getSportsKickoffReminders(), isTrue);
  });

  testWidgets('card size starts from storage and the sheet saves a choice',
      (tester) async {
    await open(tester);
    expect(find.text('Standard'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('sports-card-size')));
    await tester.tap(find.byKey(const ValueKey('sports-card-size')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Large'));
    await tester.pumpAndSettle();

    expect(storage.getSportsCardSize(), 'large');
    expect(find.text('Large'), findsOneWidget);
    expect(find.text('Standard'), findsNothing);
  });

  testWidgets('the three lists have their own rows', (tester) async {
    await open(tester);

    expect(find.byKey(const ValueKey('sports-leagues')), findsOneWidget);
    expect(find.byKey(const ValueKey('sports-teams')), findsOneWidget);
    expect(find.byKey(const ValueKey('sports-team-channels')), findsOneWidget);
  });
}
