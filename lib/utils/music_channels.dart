import '../models/channel.dart';

/// A music or radio feed's own name or category, not its stream. Providers
/// sell those in the same playlist as picture channels, and the only thing
/// that says "this one is meant to draw nothing" is how it is labelled.
final _musicWord = RegExp(r'\b(music|radio|hits)\b', caseSensitive: false);
final _fmWord = RegExp(r'\bfm\d*\b', caseSensitive: false);

/// Whether [channel] is a music or radio feed — what Settings > Playback's
/// "Treat music channels as playing" exempts from the no-picture verdict.
///
/// Deliberately a label test, never a guess about the stream: the point is
/// that the viewer can say "this channel is audio and that is fine", and the
/// channel's own name or category is the only evidence that a feed was sold
/// that way. The provider's original name counts too, so renaming
/// "MTV Music" to something shorter does not un-exempt it.
bool isMusicOrRadioChannel(Channel? channel) {
  if (channel == null) return false;
  for (final label in [channel.name, channel.originalName, channel.group]) {
    if (label == null || label.isEmpty) continue;
    if (_musicWord.hasMatch(label) || _fmWord.hasMatch(label)) return true;
  }
  return false;
}
