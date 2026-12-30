import 'dart:math' as math;

import '../models/channel.dart';

/// Decoder starvation in one 10-second sample: about 10 dropped frames a
/// second while the buffer is full. A provider problem empties the buffer;
/// this means the box's decoders are late.
const int multiviewDroppedPerSample = 100;
const int multiviewBufferedForStarvationMs = 3000;

enum MultiviewOverloadAction { none, engageSaver, tryLighterCopy, showHint }

/// One initialized tile's health counters at the 10-second sample.
class MultiviewCellSample {
  const MultiviewCellSample({
    required this.index,
    required this.player,
    required this.channelId,
    required this.live,
    required this.height,
    required this.dropped,
    required this.bufferedMs,
    required this.thinned,
  });

  final int index;

  /// Controller identity: a replaced tile starts new counters, never a huge delta.
  final Object player;
  final String channelId;
  final bool live;
  final int height;
  final int dropped;
  final int bufferedMs;
  final int thinned;
}

class MultiviewOverloadVerdict {
  const MultiviewOverloadVerdict({
    required this.action,
    required this.saverEngaged,
    required this.playing,
    required this.starved,
    this.target,
  });

  final MultiviewOverloadAction action;
  final bool saverEngaged;
  final int playing;
  final Set<int> starved;
  final int? target;
}

class _CellCounters {
  const _CellCounters(this.player, this.dropped, this.thinned);
  final Object player;
  final int dropped;
  final int thinned;
}

/// Pure Multiview overload policy: samples decoder counters, engages the frame
/// saver once, then asks for one lighter copy at a time. The screen owns the
/// timers, health reads and copy lookup.
class MultiviewOverloadTracker {
  final Map<int, _CellCounters> _last = {};
  final List<bool> _badHistory = [];
  final Set<String> _lighterTried = {};
  bool _saverEngaged = false;
  bool _hinted = false;
  int _ticks = 0;

  bool get saverEngaged => _saverEngaged;

  Set<String> get lighterTried => Set.unmodifiable(_lighterTried);

  void markTried(String channelId) => _lighterTried.add(channelId);

  void _disengage() {
    _saverEngaged = false;
    _badHistory.clear();
    _ticks = 0;
  }

  /// Called when visible/playing tiles change outside a health sample, so an
  /// Auto saver releases as soon as fewer than three screens remain.
  void notePlayingCount(int playing) {
    if (playing < 3) _disengage();
  }

  MultiviewOverloadVerdict _verdict(
      MultiviewOverloadAction action, int playing, Set<int> starved,
      {int? target}) {
    return MultiviewOverloadVerdict(
      action: action,
      saverEngaged: _saverEngaged,
      playing: playing,
      starved: starved,
      target: target,
    );
  }

  MultiviewOverloadVerdict observe({
    required List<MultiviewCellSample> samples,
    required int activeIndex,
    required String mode,
    bool lighterBusy = false,
  }) {
    final starved = <int>{};
    final thinnedDelta = <int, int>{};
    for (final sample in samples) {
      final previous = _last[sample.index];
      final samePlayer = previous != null && identical(previous.player, sample.player);
      final dropDelta = samePlayer
          ? math.max(0, sample.dropped - previous.dropped)
          : 0;
      thinnedDelta[sample.index] = samePlayer
          ? math.max(0, sample.thinned - previous.thinned)
          : 0;
      _last[sample.index] =
          _CellCounters(sample.player, sample.dropped, sample.thinned);
      if (dropDelta >= multiviewDroppedPerSample &&
          sample.bufferedMs >= multiviewBufferedForStarvationMs) {
        starved.add(sample.index);
      }
    }
    final playing = samples.length;
    if (playing < 3) {
      _disengage();
      return _verdict(MultiviewOverloadAction.none, playing, starved);
    }
    final bad = starved.length >= 2 || starved.contains(activeIndex);
    _badHistory.add(bad);
    if (_badHistory.length > 3) _badHistory.removeAt(0);
    _ticks = bad ? _badHistory.where((value) => value).length : 0;

    if (_ticks < 1) {
      return _verdict(MultiviewOverloadAction.none, playing, starved);
    }
    if (mode == 'auto' && !_saverEngaged) {
      _saverEngaged = true;
      _ticks = 0;
      _badHistory.clear();
      return _verdict(MultiviewOverloadAction.engageSaver, playing, starved);
    }
    if (_ticks < 2) {
      return _verdict(MultiviewOverloadAction.none, playing, starved);
    }
    if (lighterBusy) {
      return _verdict(MultiviewOverloadAction.none, playing, starved);
    }
    if (mode != 'off') {
      final targets = [
        for (final sample in samples)
          if (sample.index != activeIndex &&
              sample.live &&
              sample.height > 720 &&
              !_lighterTried.contains(sample.channelId))
            sample
      ]..sort((a, b) {
          final hunger = (starved.contains(b.index) ? 1 : 0) -
              (starved.contains(a.index) ? 1 : 0);
          if (hunger != 0) return hunger;
          return (thinnedDelta[a.index] ?? 0)
              .compareTo(thinnedDelta[b.index] ?? 0);
        });
      if (targets.isNotEmpty) {
        final target = targets.first;
        _lighterTried.add(target.channelId);
        _ticks = 0;
        _badHistory.clear();
        return _verdict(MultiviewOverloadAction.tryLighterCopy, playing, starved,
            target: target.index);
      }
    }
    if (!_hinted) {
      _hinted = true;
      return _verdict(MultiviewOverloadAction.showHint, playing, starved);
    }
    return _verdict(MultiviewOverloadAction.none, playing, starved);
  }
}

/// Decoded heights remembered in memory for this run, keyed by stream URL.
/// Used to rank lighter copies without opening any extra provider connection.
class MultiviewCopyHeights {
  MultiviewCopyHeights._();

  static final Map<String, int> _byUrl = {};

  static int? heightOf(Channel channel) => _byUrl[channel.url];

  static void record(Channel channel, int height) {
    final url = channel.url;
    if (url.isEmpty || height <= 0) return;
    if (_byUrl.length >= 512 && !_byUrl.containsKey(url)) {
      _byUrl.remove(_byUrl.keys.first);
    }
    _byUrl[url] = height;
  }

  static void clear() => _byUrl.clear();
}

/// Picks a known lighter copy of a channel: a measured 240-720p stream first,
/// then an explicitly tagged HD/720p or SD stream below the current label.
/// It never guesses from an unlabelled copy and never probes a stream.
class MultiviewLighterCopy {
  MultiviewLighterCopy._();

  static final RegExp _qualityWord = RegExp(
      r'(?<![\w+])(8K|4K|UHD|FHD|1080P|HD|720P|SD)(?![\w+])',
      caseSensitive: false);

  /// Higher = better. Unlabelled sits between SD and HD.
  static int qualityRank(String name) {
    var rank = -1;
    for (final match in _qualityWord.allMatches(name)) {
      final value = switch (match[1]!.toUpperCase()) {
        '8K' => 6,
        '4K' || 'UHD' => 5,
        'FHD' || '1080P' => 4,
        'HD' || '720P' => 3,
        _ => 1,
      };
      if (value > rank) rank = value;
      if (rank == 6) break;
    }
    return rank < 0 ? 2 : rank;
  }

  static String _sourceName(Channel channel) =>
      channel.originalName ?? channel.name;

  static Channel? pick({
    required Channel channel,
    required int currentHeight,
    required Iterable<Channel> candidates,
    required Set<String> occupiedIds,
    required Set<String> occupiedUrls,
    required Set<String> triedIds,
  }) {
    if (currentHeight <= 720) return null;
    final currentRank = qualityRank(_sourceName(channel));
    final eligible = <({Channel channel, bool measured, int score})>[];
    for (final candidate in candidates) {
      if (!Channel.isLiveId(candidate.rawId)) continue;
      if (candidate.id == channel.id ||
          candidate.url.isEmpty ||
          candidate.url == channel.url) {
        continue;
      }
      if (occupiedIds.contains(candidate.id) ||
          occupiedUrls.contains(candidate.url) ||
          triedIds.contains(candidate.id)) {
        continue;
      }
      final height = MultiviewCopyHeights.heightOf(candidate);
      if (height != null) {
        if (height >= 240 && height <= 720 && height < currentHeight) {
          eligible.add((channel: candidate, measured: true, score: height));
        }
        continue;
      }
      final rank = qualityRank(_sourceName(candidate));
      // Only an explicitly lighter label is safe without a measurement:
      // HD/720P (3) or SD (1) below the current copy's label.
      if (rank < currentRank && (rank == 3 || rank == 1)) {
        eligible.add((channel: candidate, measured: false, score: rank));
      }
    }
    if (eligible.isEmpty) return null;
    eligible.sort((a, b) {
      if (a.measured != b.measured) return a.measured ? -1 : 1;
      return b.score.compareTo(a.score);
    });
    return eligible.first.channel;
  }
}
