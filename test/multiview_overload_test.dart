import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/multiview_overload.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/refresh_rate.dart';

MultiviewCellSample cell(
  int index,
  Object player, {
  String? channelId,
  bool live = true,
  int height = 1080,
  int dropped = 0,
  int bufferedMs = 5000,
  int thinned = 0,
}) =>
    MultiviewCellSample(
      index: index,
      player: player,
      channelId: channelId ?? 'ch$index',
      live: live,
      height: height,
      dropped: dropped,
      bufferedMs: bufferedMs,
      thinned: thinned,
    );

List<MultiviewCellSample> cells(Object player, List<int> dropped,
        {List<int>? thinned, List<int>? heights, List<bool>? live}) =>
    [
      for (var i = 0; i < dropped.length; i++)
        cell(i, player,
            dropped: dropped[i],
            thinned: thinned == null ? 0 : thinned[i],
            height: heights == null ? 1080 : heights[i],
            live: live == null ? true : live[i])
    ];

Channel tv(String rawId, String name,
        {String playlist = 'p', String? url}) =>
    Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: name,
      originalName: name,
      group: 'Sports',
      url: url ?? 'https://example.test/$playlist/$rawId.ts',
    );

class _CandidatesPlaylist extends PlaylistManager {
  _CandidatesPlaylist(this.failover, this.merged)
      : super(StorageService(), CatalogDatabase());
  final List<Channel> failover;
  final List<Channel> merged;
  @override
  List<Channel> failoverTargetsFor(Channel channel) => failover;
  @override
  List<Channel> mergedChannels(
          {String? groupTitle, required String category}) =>
      merged;
  @override
  bool isPlaylistEnabled(String playlistId) => playlistId != 'off';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('overload tracker', () {
    test('auto engages once, then switches one silent tile at a time', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      // First sample only sets the baseline counters.
      var verdict = tracker.observe(
          samples: cells(player, [1000, 1000, 1000]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(verdict.saverEngaged, isFalse);

      // Two starved silent tiles: 100 dropped in 10 s with 5 s buffered.
      verdict = tracker.observe(
          samples: cells(player, [1000, 1100, 1100]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.engageSaver);
      expect(verdict.saverEngaged, isTrue);

      // Decoder pressure continues; the first bad sample after engaging is
      // the debounce, the second picks the lowest-index silent candidate.
      verdict = tracker.observe(
          samples: cells(player, [1000, 1200, 1200]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: cells(player, [1000, 1300, 1300]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(verdict.target, 1);
      expect(tracker.lighterTried, {'ch1'});

      // The next cycle never retries channel 1 and picks tile 3.
      verdict = tracker.observe(
          samples: cells(player, [1000, 1400, 1400]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: cells(player, [1000, 1500, 1500]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(verdict.target, 2);
      expect(tracker.lighterTried, {'ch1', 'ch2'});

      // No untried lighter target left: hint once, then stay quiet.
      verdict = tracker.observe(
          samples: cells(player, [1000, 1600, 1600]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: cells(player, [1000, 1700, 1700]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.showHint);
      verdict = tracker.observe(
          samples: cells(player, [1000, 1800, 1800]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
    });

    test('off never engages or swaps copies and hints once', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'off');
      var verdict = tracker.observe(
          samples: cells(player, [100, 100, 100]), activeIndex: 0, mode: 'off');
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(verdict.saverEngaged, isFalse);
      verdict = tracker.observe(
          samples: cells(player, [200, 200, 200]), activeIndex: 0, mode: 'off');
      expect(verdict.action, MultiviewOverloadAction.showHint);
      expect(tracker.saverEngaged, isFalse);
      expect(tracker.lighterTried, isEmpty);
      verdict = tracker.observe(
          samples: cells(player, [300, 300, 300]), activeIndex: 0, mode: 'off');
      expect(verdict.action, MultiviewOverloadAction.none);
    });

    test('always skips engagement and asks for a lighter copy directly', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'always');
      var verdict = tracker.observe(
          samples: cells(player, [100, 0, 0]), activeIndex: 0, mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: cells(player, [200, 0, 0]), activeIndex: 0, mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(tracker.saverEngaged, isFalse);
    });

    test('active tile starvation counts, but only with enough drop and buffer', () {
      var tracker = MultiviewOverloadTracker();
      var player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'auto');
      // Active tile is starved even if silent tiles are not.
      var verdict = tracker.observe(
          samples: [
            cell(0, player, dropped: 100, bufferedMs: 3000),
            cell(1, player),
            cell(2, player),
          ],
          activeIndex: 0,
          mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.engageSaver);

      tracker = MultiviewOverloadTracker();
      player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'auto');
      // One frame short of the threshold, or buffer just under 3 s: no action.
      verdict = tracker.observe(
          samples: [
            cell(0, player, dropped: 99, bufferedMs: 5000),
            cell(1, player, dropped: 100, bufferedMs: 2999),
            cell(2, player),
          ],
          activeIndex: 0,
          mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(verdict.saverEngaged, isFalse);
      verdict = tracker.observe(
          samples: [
            cell(0, player, dropped: 198, bufferedMs: 5000),
            cell(1, player, dropped: 100, bufferedMs: 2999),
            cell(2, player),
          ],
          activeIndex: 0,
          mode: 'auto');
      // Tile 0 now dropped 99 again (below 100); tile 1 buffered below 3 s.
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(verdict.saverEngaged, isFalse);
    });

    test('replacing a player resets counters and fewer than three tiles disengages',
        () {
      final tracker = MultiviewOverloadTracker();
      var player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'auto');
      // A brand-new decoder with a high absolute counter is only a baseline.
      final replacement = Object();
      var verdict = tracker.observe(
          samples: cells(replacement, [5000, 0, 0]),
          activeIndex: 0,
          mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: cells(replacement, [5100, 0, 0]),
          activeIndex: 0,
          mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.engageSaver);
      expect(tracker.saverEngaged, isTrue);

      // Dropping below three screens releases the saver.
      verdict = tracker.observe(
          samples: cells(replacement, [5100, 0]), activeIndex: 0, mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(verdict.saverEngaged, isFalse);
      expect(tracker.saverEngaged, isFalse);

      // Back to three screens with fresh bad samples engages again.
      tracker.observe(
          samples: cells(replacement, [5100, 0, 0]),
          activeIndex: 0,
          mode: 'auto');
      verdict = tracker.observe(
          samples: cells(replacement, [5200, 0, 0]),
          activeIndex: 0,
          mode: 'auto');
      expect(verdict.action, MultiviewOverloadAction.engageSaver);
    });

    test('fewer than three tiles disengage the Auto saver immediately', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      tracker.observe(
          samples: cells(player, [0, 0, 0]), activeIndex: 0, mode: 'auto');
      final engaged = tracker.observe(
          samples: cells(player, [100, 0, 0]), activeIndex: 0, mode: 'auto');
      expect(engaged.action, MultiviewOverloadAction.engageSaver);
      expect(tracker.saverEngaged, isTrue);

      // Layout shrinks to two screens: release now, not at the next 10 s sample.
      tracker.notePlayingCount(2);
      expect(tracker.saverEngaged, isFalse);
      // Returning to three tiles starts a fresh debounce/engage cycle.
      final restored = tracker.observe(
          samples: cells(player, [100, 0, 0]), activeIndex: 0, mode: 'auto');
      expect(restored.action, MultiviewOverloadAction.none);
      final again = tracker.observe(
          samples: cells(player, [200, 0, 0]), activeIndex: 0, mode: 'auto');
      expect(again.action, MultiviewOverloadAction.engageSaver);
    });

    test('lighter-copy target skips active, non-live, HD and busy states', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      List<MultiviewCellSample> sample(int drop) => [
            cell(0, player, dropped: drop),
            cell(1, player, channelId: 'vod', dropped: 0, live: false),
            cell(2, player, channelId: 'hd', dropped: 0, height: 720),
            cell(3, player, channelId: 'full', dropped: 0, height: 1080),
          ];
      tracker.observe(samples: sample(0), activeIndex: 0, mode: 'always');
      // No candidate at all (only active/ VOD / 720p), so this is the hint.
      var verdict =
          tracker.observe(samples: sample(0), activeIndex: 0, mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict =
          tracker.observe(samples: sample(100), activeIndex: 0, mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.none);
      verdict = tracker.observe(
          samples: [
            cell(0, player, dropped: 200),
            cell(1, player, channelId: 'vod', dropped: 0, live: false),
            cell(2, player, channelId: 'hd', dropped: 0, height: 720),
            cell(3, player, channelId: 'full', dropped: 0, height: 1080),
          ],
          activeIndex: 0,
          mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(verdict.target, 3);

      // A busy copy switch pauses new actions without spending the hint.
      final busy = MultiviewOverloadTracker();
      busy.observe(
          samples: cells(player, [0, 0, 0, 0]), activeIndex: 0, mode: 'always');
      busy.observe(
          samples: cells(player, [100, 100, 100, 100]),
          activeIndex: 0,
          mode: 'always');
      verdict = busy.observe(
          samples: cells(player, [200, 200, 200, 200]),
          activeIndex: 0,
          mode: 'always',
          lighterBusy: true);
      expect(verdict.action, MultiviewOverloadAction.none);
      expect(busy.lighterTried, isEmpty);
    });

    test('target prefers a starved tile, then the tile saver can barely thin', () {
      final tracker = MultiviewOverloadTracker();
      final player = Object();
      // Silent tile 2 is starved; tile 1 is not but its frame-thinning counter
      // has not grown. Tile 2 still wins because starvation comes first.
      tracker.observe(
          samples: cells(player, [0, 0, 0], thinned: [0, 0, 0], heights: [1080, 1080, 1080]),
          activeIndex: 0,
          mode: 'always');
      tracker.observe(
          samples: cells(player, [100, 0, 100], thinned: [0, 50, 10], heights: [1080, 1080, 1080]),
          activeIndex: 0,
          mode: 'always');
      var verdict = tracker.observe(
          samples: cells(player, [200, 0, 200], thinned: [0, 50, 20], heights: [1080, 1080, 1080]),
          activeIndex: 0,
          mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(verdict.target, 2);

      // Among non-starved silent tiles, fewer thinned frames wins.
      final second = MultiviewOverloadTracker();
      second.observe(
          samples: cells(player, [0, 0, 0], thinned: [0, 0, 0]), activeIndex: 0, mode: 'always');
      second.observe(
          samples: cells(player, [100, 0, 0], thinned: [0, 0, 50]), activeIndex: 0, mode: 'always');
      verdict = second.observe(
          samples: cells(player, [200, 0, 0], thinned: [0, 0, 60]), activeIndex: 0, mode: 'always');
      expect(verdict.action, MultiviewOverloadAction.tryLighterCopy);
      expect(verdict.target, 1);
    });
  });

  group('lighter copy picker', () {
    setUp(MultiviewCopyHeights.clear);

    test('quality labels are read only as whole words', () {
      expect(MultiviewLighterCopy.qualityRank('ESPN 4K'), 5);
      expect(MultiviewLighterCopy.qualityRank('ESPN UHD'), 5);
      expect(MultiviewLighterCopy.qualityRank('ESPN FHD'), 4);
      expect(MultiviewLighterCopy.qualityRank('ESPN 1080p'), 4);
      expect(MultiviewLighterCopy.qualityRank('ESPN HD'), 3);
      expect(MultiviewLighterCopy.qualityRank('ESPN 720P'), 3);
      expect(MultiviewLighterCopy.qualityRank('ESPN SD'), 1);
      expect(MultiviewLighterCopy.qualityRank('ESPN'), 2);
      expect(MultiviewLighterCopy.qualityRank('ESPN+ HD'), 3);
    });

    test('measured 240-720p copies outrank labelled guesses and higher wins',
        () {
      final source = tv('espn', 'ESPN FHD');
      final guessed = tv('espn-hd', 'ESPN HD');
      final measuredLow = tv('espn-480', 'ESPN');
      final measuredHigh = tv('espn-720', 'ESPN');
      MultiviewCopyHeights.record(measuredLow, 480);
      MultiviewCopyHeights.record(measuredHigh, 720);
      expect(MultiviewLighterCopy.pick(
              channel: source,
              currentHeight: 1080,
              candidates: [guessed, measuredLow],
              occupiedIds: const {},
              occupiedUrls: const {},
              triedIds: const {})!
          .id, measuredLow.id);
      expect(MultiviewLighterCopy.pick(
              channel: source,
              currentHeight: 1080,
              candidates: [measuredLow, measuredHigh],
              occupiedIds: const {},
              occupiedUrls: const {},
              triedIds: const {})!
          .id, measuredHigh.id);
    });

    test('without a measurement only an explicitly lower HD or SD label is safe',
        () {
      final source = tv('espn', 'ESPN FHD');
      final unlabelled = tv('espn-plain', 'ESPN');
      final hd = tv('espn-hd', 'ESPN HD');
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 1080,
          candidates: [unlabelled, hd],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), hd);
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 1080,
          candidates: [unlabelled],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
      // Unlabelled current copy (rank 2): only SD is strictly lower.
      final plainSource = tv('plain', 'ESPN');
      final sd = tv('plain-sd', 'ESPN SD');
      expect(MultiviewLighterCopy.pick(
          channel: plainSource,
          currentHeight: 1080,
          candidates: [hd, unlabelled, sd],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), sd);
      // HD current copy does not accept another HD-labelled copy.
      expect(MultiviewLighterCopy.pick(
          channel: hd,
          currentHeight: 1080,
          candidates: [tv('hd2', 'ESPN HD')],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
    });

    test('rejects current, occupied, tried, non-live and non-lighter copies', () {
      final source = tv('espn', 'ESPN FHD');
      final currentUrlDuplicate =
          tv('same-url', 'ESPN SD', url: source.url);
      final occupiedId = tv('occupied-id', 'ESPN SD');
      final occupiedUrl = tv('occupied-url', 'ESPN SD');
      final tried = tv('tried', 'ESPN SD');
      final vod = tv('xt_vod_1', 'ESPN SD');
      final heavy = tv('heavy', 'ESPN SD');
      MultiviewCopyHeights.record(heavy, 1080);
      final good = tv('good', 'ESPN SD');
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 1080,
          candidates: [
            tv('espn', 'ESPN FHD'),
            currentUrlDuplicate,
            occupiedId,
            occupiedUrl,
            tried,
            vod,
            heavy,
            good
          ],
          occupiedIds: {occupiedId.id},
          occupiedUrls: {occupiedUrl.url},
          triedIds: {tried.id}), good);
      // Never suggests an unlabelled copy for an unlabelled source, and
      // never picks when the source is already 720p or lower.
      final plain = tv('plain', 'ESPN');
      expect(MultiviewLighterCopy.pick(
          channel: plain,
          currentHeight: 1080,
          candidates: [tv('plain2', 'ESPN'), tv('plain-hd', 'ESPN HD')],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 720,
          candidates: [good],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
      // Measured 720p is lighter than an 800p source, but not equal/higher.
      final measured = tv('measured', 'ESPN');
      MultiviewCopyHeights.record(measured, 720);
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 800,
          candidates: [measured],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), measured);
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 720,
          candidates: [measured],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
      // A measured height above 720p is not a lighter copy even if the label
      // still says SD.
      final mismeasured = tv('mismeasured', 'ESPN SD');
      MultiviewCopyHeights.record(mismeasured, 1080);
      expect(MultiviewLighterCopy.pick(
          channel: source,
          currentHeight: 1080,
          candidates: [mismeasured],
          occupiedIds: const {},
          occupiedUrls: const {},
          triedIds: const {}), isNull);
    });

    test('lighterCopyCandidatesFor offers links, backup pairs and enabled live only',
        () async {
      final source = tv('espn', 'ESPN');
      final linked = tv('link', 'Linked');
      final backup = tv('espn-star', 'ESPN *');
      final merged = [
        source,
        backup,
        tv('disabled', 'Disabled', playlist: 'off'),
        tv('other-playlist-backup', 'ESPN *', playlist: 'other'),
      ];
      final manager = _CandidatesPlaylist([
        linked,
        source,
        tv('dup', 'Dup', url: linked.url),
        tv('xt_vod_3', 'VOD', playlist: 'p'),
        tv('disabled', 'Disabled', playlist: 'off'),
        tv('empty', 'Empty', url: ''),
      ], merged);
      final candidates = manager.lighterCopyCandidatesFor(source);
      expect(candidates.map((c) => c.id), ['p::link', 'p::espn-star']);
      manager.dispose();
    });
  });

  group('refresh rate target', () {
    test('matches only 50-family and 60-family streams', () {
      expect(multiviewRefreshTarget(25), 50);
      expect(multiviewRefreshTarget(25.0), 50);
      expect(multiviewRefreshTarget(49.87), 50);
      expect(multiviewRefreshTarget(50), 50);
      expect(multiviewRefreshTarget(29.97), 59.94);
      expect(multiviewRefreshTarget(30), 60);
      expect(multiviewRefreshTarget(59.94), 59.94);
      expect(multiviewRefreshTarget(60), 60);
      expect(multiviewRefreshTarget(23.976), isNull);
      expect(multiviewRefreshTarget(24), isNull);
      expect(multiviewRefreshTarget(12.5), isNull);
      expect(multiviewRefreshTarget(0), isNull);
      expect(multiviewRefreshTarget(-30), isNull);
    });
  });

  group('frame saver preference', () {
    test('defaults to auto and normalizes stored values', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService();
      await storage.init();
      expect(storage.getMultiviewFrameSaver(), 'auto');
      await storage.setMultiviewFrameSaver('always');
      expect(storage.getMultiviewFrameSaver(), 'always');
      await storage.setMultiviewFrameSaver('maybe');
      expect(storage.getMultiviewFrameSaver(), 'auto');
    });
  });
}
