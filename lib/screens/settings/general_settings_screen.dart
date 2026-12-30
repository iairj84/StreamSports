import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/app_preferences.dart';
import '../../services/live_timeshift.dart';
import '../../services/picture_in_picture_service.dart';
import '../../services/playback_service.dart';
import '../../services/storage_service.dart';
import '../../services/live_buffer.dart';
import '../../utils/live_rewind.dart';
import '../../utils/multiview_frame_saver.dart';
import '../../utils/playback_buffer.dart';
import '../../utils/skip_step.dart';
import '../../utils/tv_theme.dart';
import '../../widgets/live_resume_hint.dart';
import '../../widgets/section_label.dart';
import '../../widgets/settings_scaffold.dart';
import '../../widgets/settings_section.dart';
import '../../widgets/tv_menu_tile.dart';
import '../../widgets/tv_switch_list_tile.dart';
import '../../l10n/l10n.dart';

/// Small behaviour switches that don't belong to one feature's own screen —
/// a home for future ones too (planned candidates: start-on tab, default
/// picture fit, preferred audio language, confirm on exit).
/// Multiview is Android only (Windows has its own Multiview without the
/// tip); everything else is shown on every platform. Startup and Tabs are
/// device-wide, not per viewer profile.
///
/// No custom D-pad handling — see SettingsMenuScreen's doc comment.
class GeneralSettingsScreen extends StatefulWidget {
  const GeneralSettingsScreen({super.key});

  @override
  State<GeneralSettingsScreen> createState() => _GeneralSettingsScreenState();
}

class _GeneralSettingsScreenState extends State<GeneralSettingsScreen> {
  late final StorageService _storage = context.read<StorageService>();
  late bool _resumeAtStartup = _storage.getResumeLastChannelAtStartup();
  late bool _resumeInGuide =
      !_resumeAtStartup && _storage.getResumeLastChannelInGuide();
  late bool _showResumePill = _storage.getShowResumePill();
  late bool _pipOnHome = _storage.getPictureInPictureOnHome();
  late String _buffer = _storage.getPlaybackBuffer();
  late int _liveBufferMs = _storage.getLiveBufferMs();
  late int _liveRewindMinutes = _storage.getLiveRewindMinutes();
  late int _skipStepSeconds = _storage.getSkipSeconds();
  late String _multiviewFrameSaver = _storage.getMultiviewFrameSaver();
  late bool _detectDeadFeeds = _storage.getDetectDeadFeeds();
  late bool _musicIsPlaying = _storage.getTreatMusicAsPlaying();
  TimeshiftStorageBudget? _rewindBudget;
  int _rewindBudgetRequest = 0;

  @override
  void initState() {
    super.initState();
    if (PictureInPictureService.isAndroid) {
      unawaited(_loadLiveRewindBudget());
    }
  }

  /// Reads the device's effective pause & rewind storage cap. Keeps only the
  /// newest answer, and does nothing when native storage info is unavailable.
  Future<void> _loadLiveRewindBudget() async {
    final request = ++_rewindBudgetRequest;
    final budget = await LiveTimeshift.budget();
    if (!mounted || request != _rewindBudgetRequest) return;
    _setRewindBudget(budget);
  }

  /// Stores a fresh budget for both the row and the dialog, invalidating any
  /// older in-flight request.
  void _setRewindBudget(TimeshiftStorageBudget? budget) {
    _rewindBudgetRequest++;
    if (!mounted || (budget == null && _rewindBudget == null)) return;
    setState(() => _rewindBudget = budget);
  }

  /// Cancel is focused by default so a stray Select can't wipe anything.
  Future<bool> _confirm(String title, String message) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(tr('Clear')),
          ),
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(tr('Cancel')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _clearSearchAndChannelHistory() async {
    if (!await _confirm(tr('Clear search & channel history?'),
        tr('Removes your recent searches and the History list of live channels.'))) {
      return;
    }
    if (!mounted) return;
    final playback = context.read<PlaybackService>();
    await _storage.clearRecentSearches();
    await playback.clearRecentlyPlayed(live: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Search and channel history cleared.'))));
  }

  /// Language settings in the picker, in order. A new language = one entry
  /// here (native name, never translated) plus its dictionary in l10n.
  static const _languages = [
    ('auto', ''),
    ('en', 'English'),
    ('fr', 'Français'),
    ('es', 'Español'),
    ('it', 'Italiano'),
  ];

  String _languageLabel(String setting) => setting == 'auto'
      ? tr('Automatic')
      : _languages.firstWhere((l) => l.$1 == setting).$2;

  /// One row + a short pop-up list (current one focused) instead of a
  /// button per language, so the row stays small as languages are added.
  Future<void> _pickLanguage() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(tr('Language')),
        children: [
          for (final (code, _) in _languages)
            TvMenuTile(
              icon: Icons.translate,
              autofocus: code == L10n.setting,
              title: _languageLabel(code),
              subtitle:
                  code == 'auto' ? tr('Follows the device language') : null,
              trailing: code == L10n.setting
                  ? Icon(Icons.check,
                      color: Theme.of(dialogContext).colorScheme.primary)
                  : null,
              onTap: () => Navigator.of(dialogContext).pop(code),
            ),
        ],
      ),
    );
    if (picked != null) await _setLanguage(picked);
  }

  /// Back to home first: main.dart remounts home on a language change, but
  /// routes already pushed above it would keep their old-language strings.
  Future<void> _setLanguage(String value) async {
    if (value == L10n.setting || !mounted) return;
    final prefs = context.read<AppPreferences>();
    Navigator.of(context).popUntil((route) => route.isFirst);
    await prefs.setLanguage(value);
  }

  String get _liveBufferLabel => liveBufferChoices
      .firstWhere((choice) => choice.$1 == _liveBufferMs,
          orElse: () => liveBufferChoices.first)
      .$2;

  Future<void> _pickLiveBuffer() async {
    final choice = await showDialog<int>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
              title: Text(tr('Live buffer')),
              children: [
                for (final (ms, label) in liveBufferChoices)
                  TvMenuTile(
                    icon: Icons.av_timer,
                    autofocus: ms == _liveBufferMs,
                    title: tr(label),
                    trailing: ms == _liveBufferMs
                        ? Icon(Icons.check,
                            color: Theme.of(dialogContext).colorScheme.primary)
                        : null,
                    onTap: () => Navigator.of(dialogContext).pop(ms),
                  ),
              ],
            ));
    if (choice == null || !mounted) return;
    setState(() => _liveBufferMs = choice);
    await _storage.setLiveBufferMs(choice);
    await LiveBuffer.setDefault(choice);
  }

  String _rewindLabel(int minutes) => _rewindChoiceLabel(minutes);

  String get _liveRewindSubtitle {
    final choice = _rewindLabel(_liveRewindMinutes);
    final budget = _rewindBudget;
    if (_liveRewindMinutes <= 0 || budget == null || !budget.known) {
      return '$choice · ${tr('Keeps live channels on this device so you can pause, rewind and skip. Applies from the next channel.')}';
    }
    final free = formatStorageSize(budget.usableBytes);
    if (budget.memoryOnly) {
      return '$choice · ${tr('Memory only · {free} free', {'free': free})}';
    }
    final cap = formatStorageSize(budget.capBytes);
    final base = '$choice · ${tr('Uses up to {cap} · {free} free', {'cap': cap, 'free': free})}';
    if (budget.recommendedMinutes == 0) {
      return '$base · ${tr('Off recommended')}';
    }
    if (budget.recommendedMinutes != _liveRewindMinutes) {
      return '$base · ${tr('{minutes} min recommended', {'minutes': budget.recommendedMinutes})}';
    }
    return base;
  }

  String _skipLabel(int seconds) =>
      tr('{seconds} seconds', {'seconds': seconds});

  Future<void> _pickLiveRewind() async {
    final choice = await showDialog<int>(
        context: context,
        builder: (_) => _LiveRewindDialog(
              selected: _liveRewindMinutes,
              initial: _rewindBudget,
              onBudget: _setRewindBudget,
            ));
    if (choice == null || !mounted) return;
    setState(() => _liveRewindMinutes = choice);
    await _storage.setLiveRewindMinutes(choice);
  }

  Future<void> _pickSkipStep() async {
    final choice = await showDialog<int>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
              title: Text(tr('Skip buttons')),
              children: [
                for (final seconds in skipStepChoices)
                  TvMenuTile(
                    icon: Icons.fast_rewind_rounded,
                    autofocus: seconds == _skipStepSeconds,
                    title: _skipLabel(seconds),
                    trailing: seconds == _skipStepSeconds
                        ? Icon(Icons.check,
                            color: Theme.of(dialogContext).colorScheme.primary)
                        : null,
                    onTap: () => Navigator.of(dialogContext).pop(seconds),
                  ),
              ],
            ));
    if (choice == null || !mounted) return;
    setState(() => _skipStepSeconds = choice);
    await _storage.setSkipSeconds(choice);
    skipSeconds.value = choice;
  }

  (String, String, String) _frameSaverChoice(String id) =>
      multiviewFrameSaverChoices.firstWhere((choice) => choice.$1 == id,
          orElse: () => multiviewFrameSaverChoices.first);

  String get _frameSaverSubtitle {
    final choice = _frameSaverChoice(_multiviewFrameSaver);
    return '${tr(choice.$2)} · ${tr(choice.$3)}';
  }

  Future<void> _pickMultiviewFrameSaver() async {
    final choice = await showDialog<String>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
              title: Text(tr('Multiview frame saver')),
              children: [
                for (final (id, label, detail) in multiviewFrameSaverChoices)
                  TvMenuTile(
                    icon: Icons.filter_frames_outlined,
                    autofocus: id == _multiviewFrameSaver,
                    title: tr(label),
                    subtitle: tr(detail),
                    trailing: id == _multiviewFrameSaver
                        ? Icon(Icons.check,
                            color: Theme.of(dialogContext).colorScheme.primary)
                        : null,
                    onTap: () => Navigator.of(dialogContext).pop(id),
                  ),
              ],
            ));
    if (choice == null || !mounted) return;
    setState(() => _multiviewFrameSaver = choice);
    await _storage.setMultiviewFrameSaver(choice);
  }

  Future<void> _pickBuffer() async {
    final choice = await showDialog<String>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
              title: Text(tr('Start-up buffering')),
              children: [
                for (final preset in playbackBufferPresets)
                  TvMenuTile(
                    icon: Icons.speed,
                    autofocus: preset.id == _buffer,
                    title: tr(preset.label),
                    subtitle: tr(preset.detail),
                    trailing: preset.id == _buffer
                        ? Icon(Icons.check,
                            color: Theme.of(dialogContext).colorScheme.primary)
                        : null,
                    onTap: () => Navigator.of(dialogContext).pop(preset.id),
                  ),
              ],
            ));
    if (choice == null || !mounted) return;
    setState(() => _buffer = choice);
    await _storage.setPlaybackBuffer(choice);
    applyPlaybackBufferPreset(choice);
  }

  String get _startupLabel => _resumeAtStartup
      ? 'Full screen'
      : _resumeInGuide
          ? 'In the preview'
          : 'Do not play automatically';
  Future<void> _pickStartup() async {
    final selected = _resumeAtStartup
        ? 2
        : _resumeInGuide
            ? 1
            : 0;
    final choice = await showDialog<int>(
        context: context,
        builder: (dialogContext) => AlertDialog(
              scrollable: true,
              title: Text(tr('Playback at startup')),
              contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              content: SizedBox(
                  width: 360,
                  child: SettingsScope(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final (index, label, icon) in [
                      (
                        0,
                        'Do not play automatically',
                        Icons.pause_circle_outline
                      ),
                      (1, 'In the preview', Icons.picture_in_picture_alt),
                      (2, 'Full screen', Icons.fullscreen),
                    ])
                      TvMenuTile(
                          icon: icon,
                          title: tr(label),
                          autofocus: selected == index,
                          trailing: selected == index
                              ? const Icon(Icons.check, size: 20)
                              : const SizedBox.shrink(),
                          onTap: () => Navigator.pop(dialogContext, index)),
                  ]))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(tr('Cancel')))
              ],
            ));
    if (choice == null || !mounted) return;
    setState(() {
      _resumeAtStartup = choice == 2;
      _resumeInGuide = choice == 1;
    });
    await _storage.setResumeLastChannelAtStartup(choice == 2);
    await _storage.setResumeLastChannelInGuide(choice == 1);
  }

  @override
  Widget build(BuildContext context) {
    return withTvThemeIfNeeded(
        context,
        (context) => SettingsScaffold(
              title: tr('Playback & preferences'),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SectionLabel(tr('Language')),
                  const SizedBox(height: 4),
                  TvMenuTile(
                    icon: Icons.translate,
                    title: _languageLabel(L10n.setting),
                    subtitle: L10n.setting == 'auto'
                        ? tr('Follows the device language')
                        : null,
                    onTap: _pickLanguage,
                  ),
                  TvSwitchListTile(
                    title: Text(tr('24-hour clock')),
                    subtitle: Text(context.watch<AppPreferences>().use24h
                        ? tr('Times show as 21:30')
                        : tr('Times show as 9:30 PM')),
                    value: context.watch<AppPreferences>().use24h,
                    onChanged: (v) =>
                        context.read<AppPreferences>().setUse24h(v),
                  ),
                  const Divider(height: 24),
                  SectionLabel(tr('Playback')),
                  const SizedBox(height: 4),
                  TvMenuTile(
                    icon: Icons.speed,
                    title: tr('Start-up buffering'),
                    subtitle: tr(playbackBufferPreset(_buffer).detail),
                    onTap: _pickBuffer,
                  ),
                  TvMenuTile(
                    icon: Icons.av_timer,
                    title: tr('Live buffer'),
                    subtitle:
                        '${tr(_liveBufferLabel)} · ${tr('extra live video kept on hand so short dropouts pass unnoticed. Applies from the next channel.')}',
                    onTap: _pickLiveBuffer,
                  ),
                  if (PictureInPictureService.isAndroid)
                    TvMenuTile(
                      icon: Icons.history_rounded,
                      title: tr('Live TV pause & rewind'),
                      subtitle: _liveRewindSubtitle,
                      onTap: _pickLiveRewind,
                    ),
                  TvMenuTile(
                    icon: Icons.fast_rewind_rounded,
                    title: tr('Skip buttons'),
                    subtitle: _skipLabel(_skipStepSeconds),
                    onTap: _pickSkipStep,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: Text(
                      tr('These are two different settings, not two versions of one. Start-up buffering decides how much a stream collects before it plays; the live buffer only applies to live channels and holds extra video so provider dropouts do not interrupt the picture. Change either on its own.'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                  TvSwitchListTile(
                    title: Text(tr('Report channels that play nothing')),
                    subtitle: Text(tr(
                        'On: a feed that has played for ten seconds without drawing a frame, or ten seconds without a sound, is named on the player, and with channel links automatic failover it moves to the linked backup. Off: the player never judges a feed by its picture or its sound.')),
                    value: _detectDeadFeeds,
                    onChanged: (v) {
                      setState(() => _detectDeadFeeds = v);
                      _storage.setDetectDeadFeeds(v);
                      context.read<PlaybackService>().refreshNoPictureSettings();
                    },
                  ),
                  TvSwitchListTile(
                    title: Text(tr('Treat music channels as playing')),
                    subtitle: Text(tr(
                        'A music or radio feed is audio with nothing drawn, so it can look like a dead channel. On: those channels keep playing and are never reported as having no picture. Off: they are treated like any other feed. Only applies while dead-channel reporting is on.')),
                    value: _musicIsPlaying,
                    onChanged: _detectDeadFeeds
                        ? (v) {
                            setState(() => _musicIsPlaying = v);
                            _storage.setTreatMusicAsPlaying(v);
                            context
                                .read<PlaybackService>()
                                .refreshNoPictureSettings();
                          }
                        : null,
                  ),
                  const Divider(height: 24),
                  SectionLabel(tr('Startup')),
                  const SizedBox(height: 4),
                  TvMenuTile(
                      icon: Icons.play_circle_outline,
                      title: tr('Playback at startup'),
                      subtitle: tr(_startupLabel),
                      onTap: _pickStartup),
                  if (PictureInPictureService.isAndroid)
                    TvSwitchListTile(
                      title:
                          Text(tr('Picture-in-picture when you press Home')),
                      subtitle: Text(tr(
                          'Keeps a playing channel in a small system window after you leave the app. Off: playback stops when you leave.')),
                      value: _pipOnHome,
                      onChanged: (v) {
                        setState(() => _pipOnHome = v);
                        _storage.setPictureInPictureOnHome(v);
                        context
                            .read<PlaybackService>()
                            .pictureInPicture
                            .setAutoEnterOnLeave(v);
                      },
                    ),
                  const Divider(height: 24),
                  SettingsSection(title: tr('Multiview'), children: [
                    TvSwitchListTile(
                      title: Text(tr('Watch multiple channels')),
                      subtitle: Text(tr(
                          'Show multiview in the player and Settings. Each screen uses a provider connection.')),
                      value: !context.watch<AppPreferences>().hideMultiview,
                      onChanged: (value) => context
                          .read<AppPreferences>()
                          .setHideMultiview(!value),
                    ),
                    TvMenuTile(
                      icon: Icons.filter_frames_outlined,
                      title: tr('Multiview frame saver'),
                      subtitle: _frameSaverSubtitle,
                      onTap: _pickMultiviewFrameSaver,
                    ),
                  ]),
                  SectionLabel(tr('Resume reminder')),
                  const SizedBox(height: 4),
                  TvSwitchListTile(
                    title: Text(tr('Show the "Hold > to resume" reminder')),
                    subtitle: Text(tr(
                        'The pill at the bottom while a channel plays in the background. Off: hidden — holding Right still resumes.')),
                    value: _showResumePill,
                    onChanged: (v) {
                      setState(() => _showResumePill = v);
                      LiveResumeHint.pillEnabled.value = v;
                      _storage.setShowResumePill(v);
                    },
                  ),
                  const Divider(height: 24),
                  SectionLabel(tr('History')),
                  const SizedBox(height: 4),
                  TvMenuTile(
                    icon: Icons.manage_search,
                    title: tr('Clear search & channel history'),
                    subtitle:
                        tr('Recent searches and the live channel History'),
                    onTap: _clearSearchAndChannelHistory,
                  ),
                ],
              ),
            ));
  }
}

String _rewindChoiceLabel(int minutes) =>
    minutes == 0 ? tr('Off') : tr('{minutes} minutes', {'minutes': minutes});

Widget _rewindStorageInfo(
    BuildContext context, TimeshiftStorageBudget budget) {
  final scheme = Theme.of(context).colorScheme;
  final muted = Theme.of(context)
      .textTheme
      .bodySmall
      ?.copyWith(color: scheme.onSurfaceVariant, height: 1.35);
  final free = formatStorageSize(budget.usableBytes);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(tr('Free storage: {free}', {'free': free}),
        style: Theme.of(context).textTheme.bodyMedium),
    const SizedBox(height: 4),
    if (budget.memoryOnly)
      Text(
        tr('Storage is too low for pause & rewind on disk. It runs in memory only (about 30 seconds). Free up space or choose Off.'),
        style: muted,
      )
    else ...[
      Text(
        tr('Pause & rewind can use up to {cap} and keeps at least {reserve} free.', {
          'cap': formatStorageSize(budget.capBytes),
          'reserve': formatStorageSize(budget.reserveBytes),
        }),
        style: muted,
      ),
      const SizedBox(height: 4),
      Text(
        budget.recommendedMinutes > 0
            ? tr('Recommended: {minutes} minutes for typical HD (about 13 Mbit/s).',
                {'minutes': budget.recommendedMinutes})
            : tr('Recommended: Off. Even a 10-minute window may not fit at about 13 Mbit/s.'),
        style: muted?.copyWith(
            color: scheme.primary, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 2),
      Text(
        tr('Longer windows are shortened to stay within the limit.'),
        style: muted,
      ),
    ],
  ]);
}

/// Opens immediately with the row's budget, then refreshes it from native and
/// sends the fresh answer back so the row cannot stay stale after a cancel.
class _LiveRewindDialog extends StatefulWidget {
  const _LiveRewindDialog({
    required this.selected,
    required this.initial,
    required this.onBudget,
  });

  final int selected;
  final TimeshiftStorageBudget? initial;
  final ValueChanged<TimeshiftStorageBudget?> onBudget;

  @override
  State<_LiveRewindDialog> createState() => _LiveRewindDialogState();
}

class _LiveRewindDialogState extends State<_LiveRewindDialog> {
  TimeshiftStorageBudget? _budget;

  @override
  void initState() {
    super.initState();
    _budget = widget.initial;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final budget = await LiveTimeshift.budget();
    if (!mounted) return;
    if (budget != null || _budget != null) {
      setState(() => _budget = budget);
    }
    widget.onBudget(budget);
  }

  @override
  Widget build(BuildContext context) {
    final budget = _budget;
    return SimpleDialog(
      title: Text(tr('Live TV pause & rewind')),
      children: [
        for (final (minutes, _) in liveRewindChoices)
          TvMenuTile(
            icon: Icons.history_rounded,
            autofocus: minutes == widget.selected,
            title: _rewindChoiceLabel(minutes),
            trailing: minutes == widget.selected
                ? Icon(Icons.check,
                    color: Theme.of(context).colorScheme.primary)
                : null,
            onTap: () => Navigator.of(context).pop(minutes),
          ),
        if (budget != null && budget.known) ...[
          const Divider(height: 16),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: _rewindStorageInfo(context, budget),
          ),
        ],
      ],
    );
  }
}
