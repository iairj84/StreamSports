import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/services/kickoff_reminders.dart';
import 'package:nox_iptv/services/sports_follows.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/widgets/kickoff_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  final now = DateTime(2026, 12, 30, 19, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    await SportsFollows.load(storage).follow('nfl', 'phi', name: 'Eagles');
  });

  SportsGame game(
    String id,
    int minutes, {
    String awayId = 'phi',
    String awayName = 'Eagles',
    String homeId = 'dal',
    String homeName = 'Cowboys',
  }) =>
      SportsGame(
        id: id,
        league: sportsLeagueById('nfl')!,
        start: now.add(Duration(minutes: minutes)),
        state: GameState.pre,
        statusText: '7:10 PM',
        home: SportsTeam(
            id: homeId,
            name: homeName,
            shortName: homeName,
            abbreviation: 'HOM'),
        away: SportsTeam(
            id: awayId,
            name: awayName,
            shortName: awayName,
            abbreviation: 'AWY'),
      );

  Channel channel(String id) => Channel(
      id: id,
      rawId: id,
      playlistId: 'p',
      name: 'ESPN',
      group: 'Sports',
      url: 'http://example.test/$id');

  Future<KickoffReminders> load(
    List<SportsGame> games, {
    Map<String, Channel?> channels = const {},
    DateTime Function()? clock,
  }) async {
    final reminders = KickoffReminders(
      clock: clock,
      loadDay: (_, __) async => games,
      findChannel: (game) async => channels[game.id],
    );
    await reminders.refresh(storage: storage, now: now);
    return reminders;
  }

  Future<void> pumpBanner(
    WidgetTester tester,
    KickoffReminders reminders, {
    bool hidden = false,
    bool tv = false,
    ValueNotifier<bool>? suspended,
    void Function(KickoffReminder reminder)? onWatch,
    Duration displayDuration = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          KickoffBanner(
            reminders: reminders,
            hidden: hidden,
            isTelevision: tv,
            suspended: suspended,
            onWatch: onWatch ?? (_) {},
            clock: clock ?? () => now,
            displayDuration: displayDuration,
          ),
        ]),
      ),
    ));
    await tester.pump();
  }

  testWidgets('touch banner counts down and Watch opens its channel',
      (tester) async {
    final reminders = await load([game('g1', 10)],
        channels: {'g1': channel('c1')});
    KickoffReminder? watched;
    await pumpBanner(tester, reminders, onWatch: (r) => watched = r);

    expect(find.text('Eagles at Cowboys'), findsOneWidget);
    expect(find.text('Kicks off in 10 min'), findsOneWidget);
    expect(find.text('Watch'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('kickoff-watch')));
    await tester.pump();

    expect(watched?.game.id, 'g1');
    expect(watched?.channel?.id, 'c1');
    expect(find.text('Eagles at Cowboys'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV banner is passive with no Watch or close buttons',
      (tester) async {
    final reminders = await load([game('g1', 5)],
        channels: {'g1': channel('c1')});
    await pumpBanner(tester, reminders, tv: true);

    expect(find.text('Eagles at Cowboys'), findsOneWidget);
    expect(find.byKey(const ValueKey('kickoff-watch')), findsNothing);
    expect(find.byKey(const ValueKey('kickoff-dismiss')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('closing the banner moves to the next followed game',
      (tester) async {
    final reminders = await load([
      game('b', 8,
          awayId: 'nyg', awayName: 'Giants', homeId: 'phi', homeName: 'Eagles'),
      game('a', 3),
    ]);
    await pumpBanner(tester, reminders);

    expect(find.text('Eagles at Cowboys'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('kickoff-dismiss')));
    await tester.pump();

    expect(find.text('Eagles at Cowboys'), findsNothing);
    expect(find.text('Giants at Eagles'), findsOneWidget);
    expect(reminders.active.single.game.id, 'b');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('auto-hides after its display window and stays dismissed',
      (tester) async {
    final reminders = await load([game('g1', 5)]);
    await pumpBanner(tester, reminders,
        displayDuration: const Duration(seconds: 5));

    expect(find.text('Eagles at Cowboys'), findsOneWidget);
    expect(find.text('Watch'), findsNothing);

    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.text('Eagles at Cowboys'), findsNothing);

    await reminders.refresh(storage: storage, now: now);
    await tester.pump();
    expect(find.text('Eagles at Cowboys'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('hidden hub and open Multiview hide it without dismissing',
      (tester) async {
    final reminders = await load([game('g1', 5)]);
    final suspended = ValueNotifier<bool>(false);

    await pumpBanner(tester, reminders, hidden: true, suspended: suspended);
    expect(find.text('Eagles at Cowboys'), findsNothing);
    expect(reminders.active, hasLength(1));

    await pumpBanner(tester, reminders,
        hidden: false, suspended: suspended);
    expect(find.text('Eagles at Cowboys'), findsOneWidget);

    suspended.value = true;
    await tester.pump();
    expect(find.text('Eagles at Cowboys'), findsNothing);
    expect(reminders.active, hasLength(1));

    suspended.value = false;
    await tester.pump();
    expect(find.text('Eagles at Cowboys'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('backgrounding hides it without dismissing until resumed',
      (tester) async {
    final reminders = await load([game('g1', 5)]);
    await pumpBanner(tester, reminders,
        displayDuration: const Duration(seconds: 5));
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    expect(find.text('Eagles at Cowboys'), findsOneWidget);

    // A paused binding stops drawing frames, so only the dismiss timer can
    // prove itself here: without the pause it would fire during this wait.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(reminders.active, hasLength(1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Eagles at Cowboys'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('countdown updates every five seconds', (tester) async {
    var clockNow = now;
    final reminders = await load([game('g1', 10)]);
    await pumpBanner(tester, reminders, clock: () => clockNow);

    expect(find.text('Kicks off in 10 min'), findsOneWidget);
    clockNow = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 5));

    expect(find.text('Kicks off in 9 min'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
