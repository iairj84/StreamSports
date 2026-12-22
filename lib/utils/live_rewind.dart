/// Settings > Playback > Live TV pause & rewind: (minutes, label). 0 is off.
const liveRewindChoices = <(int, String)>[
  (0, 'Off'),
  (10, '10 minutes'),
  (30, '30 minutes'),
  (60, '60 minutes'),
];

const defaultLiveRewindMinutes = 30;

/// Compact storage size for the Live TV pause & rewind settings: "4.2 GB" or
/// "120 MB".
String formatStorageSize(int bytes) {
  const gb = 1024 * 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  return '${(bytes / (1024 * 1024)).round()} MB';
}
