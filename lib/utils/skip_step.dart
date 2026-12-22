import 'package:flutter/foundation.dart';

/// Settings > Playback > Skip buttons: the number of seconds a tap jumps.
const skipStepChoices = <int>[5, 10, 15, 30, 60];
const defaultSkipSeconds = 10;

/// Current skip step for the player controls. Settings updates it in place so
/// an open player follows a change without rebuilding the native video.
final ValueNotifier<int> skipSeconds = ValueNotifier<int>(defaultSkipSeconds);

bool isValidSkipSeconds(int seconds) => skipStepChoices.contains(seconds);
