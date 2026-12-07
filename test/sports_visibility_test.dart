import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/widgets/iptv_bottom_bar.dart';
import 'package:nox_iptv/widgets/main_navigation_rail.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _ignore(String value) {}

/// The Sports entry is hidden through one pref, beside `hideMovies` and
/// `hideMultiview`. These cases pin the default, the round-trip and the
/// notification the rail and the tab bar rebuild from.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  test('the Sports entry is shown until it is hidden', () {
    expect(storage.getHideSports(), isFalse);
    expect(prefs.hideSports, isFalse);
  });

  test('hiding it survives a fresh AppPreferences', () async {
    await storage.setHideSports(true);
    final fresh = AppPreferences(storage);
    await fresh.init();
    addTearDown(fresh.dispose);

    expect(fresh.hideSports, isTrue);
  });

  test('setting it notifies once and persists', () async {
    var notifications = 0;
    prefs.addListener(() => notifications++);

    prefs.setHideSports(true);
    await Future<void>.delayed(Duration.zero);

    expect(prefs.hideSports, isTrue);
    expect(notifications, 1);
    expect(storage.getHideSports(), isTrue);
  });

  testWidgets('the TV rail drops Sports, and only Sports', (tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppPreferences>.value(
        value: prefs,
        child: const MaterialApp(
            home: Scaffold(
                body: SizedBox(
                    width: 200,
                    height: 400,
                    child: MainNavigationRail(
                        selected: 'live', onSelect: _ignore))))));
    expect(find.byKey(const ValueKey('main-nav-sports')), findsOneWidget);

    prefs.setHideSports(true);
    await tester.pump();

    expect(find.byKey(const ValueKey('main-nav-sports')), findsNothing);
    expect(find.byKey(const ValueKey('main-nav-live')), findsOneWidget);
    expect(find.byKey(const ValueKey('main-nav-settings')), findsOneWidget);
  });

  testWidgets('the phone tab bar drops Sports, and only Sports',
      (tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppPreferences>.value(
        value: prefs,
        child: const MaterialApp(
            home: Scaffold(
                bottomNavigationBar:
                    IptvBottomBar(selected: 'live', onSelect: _ignore)))));
    expect(find.byKey(const ValueKey('bottom-sports')), findsOneWidget);

    prefs.setHideSports(true);
    await tester.pump();

    expect(find.byKey(const ValueKey('bottom-sports')), findsNothing);
    expect(find.byKey(const ValueKey('bottom-live')), findsOneWidget);
    expect(find.byKey(const ValueKey('bottom-settings')), findsOneWidget);
  });
}
