import 'dart:async';

import 'package:flutter/services.dart';
import 'package:video_player_hdr/video_player_hdr.dart';

import '../models/channel.dart';
import 'playback_timeline.dart';
import 'subtitle_tracks.dart';

/// True when the rolling live copy should be armed for this playback.
///
/// Catch-up is a finite recording served from the provider's archive and VOD
/// has no live edge, so neither gets a copy. HLS and unsupported streams are
/// rejected natively and simply keep the existing live path.
bool shouldArmLiveTimeshift({
  required Channel? channel,
  required bool live,
  required bool catchUp,
}) =>
    live && !catchUp && channel != null && Channel.isLiveId(channel.rawId);

/// The native device storage budget for Live TV pause & rewind. Comes from the
/// same policy that the native Timeshift copy uses, so Settings and playback
/// agree.
class TimeshiftStorageBudget {
  const TimeshiftStorageBudget({
    required this.memoryOnly,
    required this.capBytes,
    required this.usableBytes,
    required this.totalBytes,
    required this.reserveBytes,
    required this.recommendedMinutes,
  });

  final bool memoryOnly;
  final int capBytes;
  final int usableBytes;
  final int totalBytes;
  final int reserveBytes;
  final int recommendedMinutes;

  /// False when storage stats could not be read (for example on older builds).
  /// A full device still has a known budget: zero free and memory only.
  bool get known => usableBytes > 0 || totalBytes > 0;

  static int _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;

  /// Returns null when [map] is not a storage budget.
  static TimeshiftStorageBudget? fromMap(Map<String, dynamic>? map) {
    if (map == null ||
        (map['usableBytes'] == null && map['totalBytes'] == null)) {
      return null;
    }
    return TimeshiftStorageBudget(
      memoryOnly: map['memoryOnly'] == true,
      capBytes: _int(map['capBytes']),
      usableBytes: _int(map['usableBytes']),
      totalBytes: _int(map['totalBytes']),
      reserveBytes: _int(map['reserveBytes']),
      recommendedMinutes: _int(map['recommendedMinutes']),
    );
  }
}

/// Forwards the live pause/rewind setting and jumps to the vendored Android
/// player over the existing playback-timeline channel. No new player or
/// provider connection is created here.
class LiveTimeshift {
  LiveTimeshift._();

  static const _channel = PlaybackTimelineBridge.channel;

  /// Arms the rolling copy on [controller] and keeps [minutes] at most.
  /// Returns true when native accepted it (the copy starts at the next read).
  static Future<bool> configure(
    VideoPlayerHdrController controller, {
    required int minutes,
  }) async {
    if (SubtitleTracks.playerIdOf(controller) < 0) return false;
    try {
      final answer = await _channel
          .invokeMapMethod<String, dynamic>('setTimeshift', {
            'playerId': SubtitleTracks.playerIdOf(controller),
            'on': minutes > 0,
            'minutes': minutes,
          })
          .timeout(const Duration(seconds: 1));
      return answer?['on'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      // Widget tests and older plugin builds may answer with a bool or nothing;
      // arming is an enhancement and must never block tune-in.
      return false;
    }
  }

  /// The effective storage cap and free space, or null when native storage
  /// information is unavailable.
  static Future<TimeshiftStorageBudget?> budget() async {
    try {
      final answer = await _channel
          .invokeMapMethod<String, dynamic>('timeshiftBudget');
      return TimeshiftStorageBudget.fromMap(answer);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// The native copy state, or null when this player has no copy/HLS.
  static Future<Map<String, dynamic>?> state(
      VideoPlayerHdrController controller) async {
    if (SubtitleTracks.playerIdOf(controller) < 0) return null;
    try {
      return await _channel
          .invokeMapMethod<String, dynamic>('timeshiftState', {
        'playerId': SubtitleTracks.playerIdOf(controller),
      }).timeout(const Duration(seconds: 1));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Moves the picture by [deltaMs] in the copy (negative = back).
  static Future<Map<String, dynamic>?> jump(
      VideoPlayerHdrController controller, int deltaMs) async {
    if (SubtitleTracks.playerIdOf(controller) < 0) return null;
    try {
      return await _channel
          .invokeMapMethod<String, dynamic>('timeshiftJump', {
        'playerId': SubtitleTracks.playerIdOf(controller),
        'deltaMs': deltaMs,
      }).timeout(const Duration(seconds: 1));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    } catch (_) {
      return null;
    }
  }
}
