/// Settings > Playback > Multiview frame saver: (id, label, detail).
const multiviewFrameSaverChoices = <(String, String, String)>[
  ('auto', 'Auto', 'Starts when screens fall behind'),
  ('always', 'Always', 'Starts with the first screen'),
  ('off', 'Off', 'Full quality, no lighter copies'),
];

const defaultMultiviewFrameSaver = 'auto';

bool isValidMultiviewFrameSaver(String? value) =>
    value == 'auto' || value == 'always' || value == 'off';

String normalizeMultiviewFrameSaver(String? value) =>
    isValidMultiviewFrameSaver(value) ? value! : defaultMultiviewFrameSaver;
