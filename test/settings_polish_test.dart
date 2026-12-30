import 'package:nox_iptv/widgets/tv_switch_list_tile.dart';
import 'package:nox_iptv/screens/settings/playlist_manager_screen.dart';
import 'package:nox_iptv/screens/settings/group_management_screen.dart';
import 'package:nox_iptv/screens/settings/theme_screen.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/widgets/iptv_bottom_bar.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_timeline.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/skip_step.dart';
import 'package:nox_iptv/screens/settings/settings_menu_screen.dart';
import 'package:nox_iptv/screens/settings/general_settings_screen.dart';
import 'package:nox_iptv/screens/settings/epg_settings_screen.dart';
import 'package:nox_iptv/utils/guide_enrichment.dart';
import 'package:nox_iptv/utils/tv_theme.dart';

class Guide extends EpgService {
  Guide(super.storage);
  int clears = 0;
  @override
  Future<void> clearAll() async {
    clears++;
  }

  final requests = <String>[];
  Completer<void>? pending;
  @override
  Future<void> refresh(String url,
      {required Set<String> knownChannelIds,
      Set<String> knownChannelNames = const {},
      Map<String, String> headers = const {}}) async {
    requests.add(url);
    if (pending != null) await pending!.future;
  }
}

class Playlist extends PlaylistManager {
  Playlist(StorageService storage) : super(storage, CatalogDatabase());
  final calls = <String>[];
  Completer<void>? cleanup;
  @override
  Future<int> tidyThaiChannels() async {
    calls.add('cleanup');
    if (cleanup != null) await cleanup!.future;
    return 1;
  }

  @override
  Future<int> applyGuideEnrichment(EpgService epg,
      {Set<String>? allowedSources, bool primaryOnly = false}) async {
    calls.add('local');
    return 1;
  }

  @override
  Set<String> thaiGuideCandidates(EpgService epg) => {'regional'};
  @override
  Future<int> applyThaiGuide(EpgService epg) async {
    calls.add('supplement');
    return 1;
  }

  @override
  Set<String> guideEnrichmentCandidates(
          EpgService epg, GuideEnrichmentSource source) =>
      {'guide'};
}

void main() {
  late StorageService storage;
  late AppPreferences prefs;
  late Playlist playlist;
  late Guide guide;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    playlist = Playlist(storage);
    guide = Guide(storage);
  });
  tearDown(() {
    skipSeconds.value = defaultSkipSeconds;
    prefs.dispose();
    playlist.dispose();
    guide.dispose();
  });
  /// The settings lists are lazily built: tiles below the fold do not
  /// exist yet on short screens, so ensureVisible (which needs an element)
  /// throws while the tile is still unbuilt. Drag from mid-screen until the
  /// tile exists, then reveal it normally. dragFrom needs no scrollable
  /// finder, which is ambiguous here (nested scrollables).
  Future<void> revealTile(
      WidgetTester tester, Finder tile, Size size) async {
    final center = Offset(size.width / 2, size.height / 2);
    for (var i = 0; i < 30 && tile.evaluate().isEmpty; i++) {
      await tester.dragFrom(center, const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, Widget page, Size size,
      {double scale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider<EpgService>.value(value: guide),
        ],
        child: MaterialApp(
            theme: buildAppTheme(prefs.palette),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: page)));
    await tester.pumpAndSettle();
  }

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(844, 390),
    const Size(1280, 720)
  ]) {
    testWidgets('settings and startup choices fit $size', (tester) async {
      await open(tester, const SettingsMenuScreen(), size);
      expect(find.text('Your TV'), findsOneWidget);
      expect(find.textContaining('noxqcx'), findsNothing);
      await revealTile(tester, find.text('Playback & preferences'), size);
      await tester.tap(find.text('Playback & preferences'));
      await tester.pumpAndSettle();
      await revealTile(tester, find.text('Playback at startup'), size);
      await tester.tap(find.text('Playback at startup'));
      await tester.pumpAndSettle();
      expect(find.text('Do not play automatically'), findsWidgets);
      expect(tester.takeException(), isNull);
      // Dialog content is not lazily built: once open, the option exists.
      await tester.ensureVisible(find.text('Full screen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Full screen'));
      await tester.pumpAndSettle();
      expect(storage.getResumeLastChannelAtStartup(), isTrue);
      expect(storage.getResumeLastChannelInGuide(), isFalse);
      await tester.tap(find.text('Playback at startup'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('In the preview'));
      await tester.pumpAndSettle();
      expect(storage.getResumeLastChannelAtStartup(), isFalse);
      expect(storage.getResumeLastChannelInGuide(), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('remote activates focused settings entry', (tester) async {
    await open(tester, const SettingsMenuScreen(), const Size(1280, 720));
    Focus.of(tester.element(find.text('Playback & preferences')))
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    // The row is far enough down the Playback list to be unbuilt at 720, so
    // reaching it is part of opening the screen; the assertion below is still
    // that this screen, and not another, was the one that opened.
    await revealTile(
        tester, find.text('Playback at startup'), const Size(1280, 720));
    expect(find.text('Playback at startup'), findsOneWidget);
  });
  testWidgets(
      'group management has independent content tabs and a persistent Done button',
      (tester) async {
    await open(tester, const GroupManagementScreen(playlistId: 'fixture'),
        const Size(1280, 720));
    expect(tester.widget<TabBar>(find.byType(TabBar)).tabs, hasLength(3));
    expect(find.text('Movies'), findsOneWidget);
    expect(find.text('Series'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('group-done')).hitTestable(), findsOneWidget);
    expect(find.text('Confirm'), findsNothing);
    await tester.tap(find.text('Movies').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('unused movie and series navigation options are removed',
      (tester) async {
    await open(tester, const GeneralSettingsScreen(), const Size(390, 844));
    expect(find.text('Movies'), findsNothing);
    expect(find.text('TV Shows'), findsNothing);
    expect(find.text('Clear Movies & TV Shows history'), findsNothing);
  });
  testWidgets('source choices persist without starting downloads',
      (tester) async {
    await open(tester, const EpgSettingsScreen(), const Size(390, 844));
    expect(find.text('Fill guide gaps'), findsNothing);
    await tester.ensureVisible(find.text('Australia'));
    await tester.tap(find.text('Australia'));
    await tester.pumpAndSettle();
    expect(storage.getSupplementaryGuideSelection(), {'au'});
    expect(guide.requests, isEmpty);
    await tester.tap(find.text('Australia'));
    await tester.pumpAndSettle();
    expect(storage.getSupplementaryGuideSelection(), isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets('settings support enlarged phone text', (tester) async {
    await open(tester, const SettingsMenuScreen(), const Size(320, 640),
        scale: 1.4);
    await tester.drag(find.byType(ListView), const Offset(0, -550));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'guide page exposes only automatic maintenance and confirms guide-only clear',
      (tester) async {
    await open(tester, const EpgSettingsScreen(), const Size(390, 844));
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('Guide matching'), findsNothing);
    expect(find.text('Channel links'), findsNothing);
    await tester.scrollUntilVisible(find.text('Clear guide listings'), 160);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear guide listings'));
    await tester.pumpAndSettle();
    expect(guide.clears, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(guide.clears, 0);
    await tester.scrollUntilVisible(find.text('Clear guide listings'), 160);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear guide listings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear listings'));
    await tester.pumpAndSettle();
    expect(guide.clears, 1);
    expect(tester.takeException(), isNull);
  });
  test(
      'retired palette resolves to the current theme without resetting preferences',
      () async {
    await storage.setPaletteId('dark_gold');
    await storage.setGuideViewMode('live');
    final restored = AppPreferences(storage);
    await restored.init();
    expect(restored.palette.id, 'classic_tv');
    expect(restored.guideViewMode, 'timeline');
    expect(AppConstants.cyberpunkPalettes, hasLength(13));
    restored.dispose();
  });
  testWidgets('themes persist and old layout switches are absent',
      (tester) async {
    await open(tester, const ThemeScreen(), const Size(320, 640));
    expect(find.text('Channel list'), findsNothing);
    expect(find.text('Schedule grid'), findsNothing);
    // Top-down: the list is taller than a 320x640 viewport now that more
    // palettes exist, so each next tile sits below the one just tapped.
    for (final (label, id) in [
      ('Dark grey', 'classic_tv'),
      ('OLED black', 'oled'),
      ('Light', 'light')
    ]) {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(storage.getPaletteId(), id);
      final restored = AppPreferences(storage);
      await restored.init();
      expect(restored.palette.id, id);
      restored.dispose();
    }
    expect(tester.takeException(), isNull);
  });
  testWidgets('settings keeps navigation and exposes the moved tools',
      (tester) async {
    // Tall enough for every settings section plus the phone bottom bar, so
    // the lazy list keeps both Playlists & guide and Viewing tools built.
    await open(tester, const SettingsMenuScreen(includeTools: true),
        const Size(390, 1600));
    expect(find.byKey(const ValueKey('bottom-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('bottom-more')), findsNothing);
    expect(tester.widget<IptvBottomBar>(find.byType(IptvBottomBar)).selected,
        'settings');
    expect(find.text('Search'), findsNothing);
    expect(find.text('Refresh playlists'), findsNothing);
    expect(find.text('Switch profile'), findsNothing);
    prefs.setHideMultiview(false);
    await tester.pumpAndSettle();
    expect(prefs.hideMultiview, isFalse);
    expect(find.text('Multiview'), findsOneWidget);
    await tester.tap(find.text('Playlists & guide'));
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistManagerScreen), findsOneWidget);
    expect(find.text('Refresh playlists'), findsOneWidget);
    expect(find.text('TV guide'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('live pause, rewind and skip settings persist', (tester) async {
    const size = Size(390, 844);
    await open(tester, const GeneralSettingsScreen(), size);
    await revealTile(tester, find.text('Live TV pause & rewind'), size);
    await tester.tap(find.text('Live TV pause & rewind'));
    await tester.pumpAndSettle();
    expect(find.text('10 minutes'), findsOneWidget);
    await tester.tap(find.text('10 minutes'));
    await tester.pumpAndSettle();
    expect(storage.getLiveRewindMinutes(), 10);

    await revealTile(tester, find.text('Skip buttons'), size);
    await tester.tap(find.text('Skip buttons'));
    await tester.pumpAndSettle();
    expect(find.text('15 seconds'), findsOneWidget);
    await tester.tap(find.text('15 seconds'));
    await tester.pumpAndSettle();
    expect(storage.getSkipSeconds(), 15);
    expect(skipSeconds.value, 15);
    expect(tester.takeException(), isNull);
  });
  testWidgets('live pause & rewind shows storage cap and recommendation',
      (tester) async {
    const gb = 1024 * 1024 * 1024;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel,
        (call) async {
      if (call.method != 'timeshiftBudget') return null;
      return {
        'memoryOnly': false,
        'capBytes': 4 * gb,
        'usableBytes': 8 * gb,
        'totalBytes': 16 * gb,
        'reserveBytes': 16 * gb ~/ 10,
        'recommendedMinutes': 30,
      };
    });
    addTearDown(() => messenger
        .setMockMethodCallHandler(PlaybackTimelineBridge.channel, null));
    const size = Size(390, 844);
    await open(tester, const GeneralSettingsScreen(), size);
    await revealTile(tester, find.text('Live TV pause & rewind'), size);
    expect(find.textContaining('Uses up to 4.0 GB · 8.0 GB free'), findsOneWidget);
    await tester.tap(find.text('Live TV pause & rewind'));
    await tester.pumpAndSettle();
    expect(find.text('Free storage: 8.0 GB'), findsOneWidget);
    expect(find.textContaining('can use up to 4.0 GB and keeps at least 1.6 GB free'),
        findsOneWidget);
    expect(
        find.text('Recommended: 30 minutes for typical HD (about 13 Mbit/s).'),
        findsOneWidget);
    await tester.tap(find.text('60 minutes'));
    await tester.pumpAndSettle();
    expect(storage.getLiveRewindMinutes(), 60);
    expect(find.textContaining('60 minutes · Uses up to 4.0 GB'), findsOneWidget);
    expect(find.textContaining('30 min recommended'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('low storage shows memory-only pause & rewind advice',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel,
        (call) async {
      if (call.method != 'timeshiftBudget') return null;
      return {
        'memoryOnly': true,
        'capBytes': 32 * 1024 * 1024,
        'usableBytes': 100 * 1024 * 1024,
        'totalBytes': 8 * 1024 * 1024 * 1024,
        'reserveBytes': 1024 * 1024 * 1024,
        'recommendedMinutes': 0,
      };
    });
    addTearDown(() => messenger
        .setMockMethodCallHandler(PlaybackTimelineBridge.channel, null));
    const size = Size(390, 844);
    await open(tester, const GeneralSettingsScreen(), size);
    await revealTile(tester, find.text('Live TV pause & rewind'), size);
    expect(find.textContaining('Memory only · 100 MB free'), findsOneWidget);
    await tester.tap(find.text('Live TV pause & rewind'));
    await tester.pumpAndSettle();
    expect(find.text('Free storage: 100 MB'), findsOneWidget);
    expect(find.textContaining('runs in memory only'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('dialog refresh updates the row after cancel, even at 0 MB free',
      (tester) async {
    var calls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlaybackTimelineBridge.channel,
        (call) async {
      if (call.method != 'timeshiftBudget') return null;
      calls++;
      if (calls == 1) {
        return {
          'memoryOnly': false,
          'capBytes': 4 * 1024 * 1024 * 1024,
          'usableBytes': 8 * 1024 * 1024 * 1024,
          'totalBytes': 16 * 1024 * 1024 * 1024,
          'reserveBytes': 16 * 1024 * 1024 * 1024 ~/ 10,
          'recommendedMinutes': 30,
        };
      }
      return {
        'memoryOnly': true,
        'capBytes': 32 * 1024 * 1024,
        'usableBytes': 0,
        'totalBytes': 16 * 1024 * 1024 * 1024,
        'reserveBytes': 16 * 1024 * 1024 * 1024 ~/ 10,
        'recommendedMinutes': 0,
      };
    });
    addTearDown(() => messenger
        .setMockMethodCallHandler(PlaybackTimelineBridge.channel, null));
    const size = Size(390, 844);
    await open(tester, const GeneralSettingsScreen(), size);
    await revealTile(tester, find.text('Live TV pause & rewind'), size);
    expect(find.textContaining('Uses up to 4.0 GB · 8.0 GB free'), findsOneWidget);
    await tester.tap(find.text('Live TV pause & rewind'));
    await tester.pumpAndSettle();
    expect(find.text('Free storage: 0 MB'), findsOneWidget);
    expect(find.textContaining('runs in memory only'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Memory only · 0 MB free'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('multiview can be enabled while media hub remains removed',
      (tester) async {
    await open(tester, const GeneralSettingsScreen(), const Size(390, 844));
    expect(find.text('Media Hub'), findsNothing);
    await revealTile(
        tester, find.text('Watch multiple channels'), const Size(390, 844));
    final tile = tester.widget<TvSwitchListTile>(find.ancestor(
        of: find.text('Watch multiple channels'),
        matching: find.byType(TvSwitchListTile)));
    expect(tile.value, isTrue);
    expect(tile.onChanged, isNotNull);
  });
  testWidgets('multiview frame saver setting persists auto, always and off',
      (tester) async {
    const size = Size(390, 844);
    await open(tester, const GeneralSettingsScreen(), size);
    await revealTile(tester, find.text('Multiview frame saver'), size);
    expect(find.textContaining('Auto · Starts when screens fall behind'),
        findsOneWidget);
    await tester.tap(find.text('Multiview frame saver'));
    await tester.pumpAndSettle();
    final dialog = find.byType(SimpleDialog);
    expect(find.descendant(of: dialog, matching: find.text('Full quality, no lighter copies')),
        findsOneWidget);
    await tester.tap(find.descendant(of: dialog, matching: find.text('Always')));
    await tester.pumpAndSettle();
    expect(storage.getMultiviewFrameSaver(), 'always');
    expect(find.textContaining('Always · Starts with the first screen'),
        findsOneWidget);
    await tester.tap(find.text('Multiview frame saver'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(SimpleDialog), matching: find.text('Off')));
    await tester.pumpAndSettle();
    expect(storage.getMultiviewFrameSaver(), 'off');
    expect(find.textContaining('Off · Full quality, no lighter copies'),
        findsOneWidget);
    await tester.tap(find.text('Multiview frame saver'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(SimpleDialog), matching: find.text('Auto')));
    await tester.pumpAndSettle();
    expect(storage.getMultiviewFrameSaver(), 'auto');
    expect(tester.takeException(), isNull);
  });
}
