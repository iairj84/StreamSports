import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _BlockGuidePlaylist extends PlaylistManager {
  _BlockGuidePlaylist(StorageService storage)
      : super(storage, CatalogDatabase());

  final live = Channel(
      id: 'p::one',
      rawId: 'one',
      playlistId: 'p',
      name: 'Test channel',
      group: 'Test group',
      url: 'https://example.invalid/live');

  @override
  bool get hasLiveChannels => true;

  @override
  List<Channel> get channels => [live];

  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Test group', playlistId: 'p', channels: [live])
      ];

  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      [live];
}

class _BlockGuideEpg extends EpgService {
  _BlockGuideEpg(super.storage, this.programs);

  final List<EpgProgram> programs;

  @override
  List<EpgProgram> getPrograms(String channelId) => programs;
}

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
  });

  testWidgets(
      'off-screen guide blocks draw only near the screen and focus reaches '
      'them after scrolling', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: false,
    });
    final now = DateTime.now();
    final base = DateTime(now.year, now.month, now.day, now.hour,
            now.minute - now.minute % 30)
        .subtract(const Duration(hours: 2));
    final programs = [
      for (var i = 0; i < 220; i++)
        EpgProgram(
            channelId: 'one',
            title: 'Episode $i',
            start: base.add(Duration(minutes: i * 5)),
            stop: base.add(Duration(minutes: (i + 1) * 5)))
    ];
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'timeline';
    prefs.guideFullVideo = false;
    final playlist = _BlockGuidePlaylist(storage);
    final playback = PlaybackService(storage, playlist);
    final epg = _BlockGuideEpg(storage, programs);
    await tester.pumpWidget(MultiProvider(providers: [
      Provider.value(value: storage),
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
      ChangeNotifierProvider.value(value: playback),
      ChangeNotifierProvider<EpgService>.value(value: epg),
    ], child: const MaterialApp(home: TvHomeScreen())));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      playback.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });

    final timeline = find
        .byWidgetPredicate((w) => w.runtimeType.toString() == '_TimelineGuide');
    (tester.state(timeline) as dynamic).restoreFocusToChannel('p::one');
    await tester.pumpAndSettle();

    final scroll = tester
        .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('guide-time-scroll')))
        .controller!;
    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;

    List<Widget> realBlocks() => find
        .byWidgetPredicate((w) => w.runtimeType.toString() == '_ProgramBlock')
        .evaluate()
        .map((e) => e.widget)
        .where((w) => (w as dynamic).program != null)
        .toList();

    bool nearScreen(Widget block) {
      final dynamic b = block;
      final left = scroll.offset;
      return (b.blockLeft as double) < left + screenWidth &&
          (b.blockLeft as double) + (b.blockWidth as double) > left;
    }

    bool hasFocus(Widget block) {
      var found = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        if (identical(e.widget, block)) {
          found = true;
          return false;
        }
        return true;
      });
      return found;
    }

    List<String> labels(Widget block) => find
            .descendant(
                of: find.byWidget(block),
                matching: find.byType(Text),
                skipOffstage: false)
            .evaluate()
            .map((e) {
          final t = e.widget as Text;
          return t.data ?? t.textSpan?.toPlainText() ?? '';
        }).toList();

    void expectCull() {
      final blocks = realBlocks();
      expect(blocks, isNotEmpty);
      for (final block in blocks) {
        final dynamic b = block;
        final title = (b.program as EpgProgram).title;
        final texts = labels(block);
        if (!nearScreen(block) && !hasFocus(block)) {
          expect(texts, isEmpty,
              reason: 'Off-screen block "$title" must not draw its label');
        } else {
          expect(texts, contains(title),
              reason: 'Visible or focused block "$title" must draw its label');
        }
      }
    }

    EpgProgram? focusedProgram() {
      EpgProgram? result;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        if (e.widget.runtimeType.toString() == '_ProgramBlock') {
          result = (e.widget as dynamic).program as EpgProgram?;
          return false;
        }
        return true;
      });
      return result;
    }

    expect(focusedProgram(), isNotNull);
    expectCull();
    final initialCulled =
        realBlocks().where((b) => !nearScreen(b) && !hasFocus(b)).toList();
    expect(initialCulled, isNotEmpty,
        reason: 'The time window includes blocks beyond the screen edge');

    // Scroll across time without moving focus. The old focused block stays
    // drawn, blocks around the new scroll position become drawn, and the
    // unfocused ones between or beyond stay placeholders.
    final targetSlot = DateTime(now.year, now.month, now.day, now.hour,
            now.minute - now.minute % 30)
        .add(const Duration(minutes: 30));
    final slotBlock = realBlocks().firstWhere((b) {
      final dynamic p = (b as dynamic).program as EpgProgram;
      return p.start == targetSlot;
    });
    scroll.jumpTo(scroll.offset + const Duration(minutes: 45).inMinutes * 6);
    await tester.pumpAndSettle();
    expectCull();
    expect(nearScreen(slotBlock), isFalse,
        reason: 'A block 30 minutes ahead sits behind the scrolled viewport');
    expect(labels(slotBlock), isEmpty,
        reason: 'The scrolled-past block is a focus placeholder, not drawn');

    // Moving focus to that already-mounted off-screen block both reaches it
    // and scrolls the guide back to its slot, so its label is drawn again.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focusedProgram()?.start, targetSlot);
    expect(nearScreen(slotBlock), isTrue);
    expect(
        labels(slotBlock),
        contains(
            'Episode ${programs.indexWhere((p) => p.start == targetSlot)}'));
    expectCull();

    // Keep moving through scrolled windows: focus advances and every
    // off-screen, unfocused block stays a placeholder.
    for (var step = 1; step <= 3; step++) {
      final before = scroll.offset;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(before));
      expect(focusedProgram(), isNotNull);
      expectCull();
    }
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
