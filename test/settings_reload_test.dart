import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_android/video_player_android.dart';

import 'package:nox_iptv/l10n/l10n.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/backup_service.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/playback_buffer.dart';
import 'package:nox_iptv/widgets/live_resume_hint.dart';

/// AUD-005: restoring a backup or receiving a transfer replaces the stored
/// settings, so the running device must re-read them (theme, clock, language,
/// resume pill and playback buffer) without a restart.
const _oldPrefs = {
  'iptv_classic_layout_v1': true,
  'iptv_library_tabs_v1': true,
  'iptv_multiview_v1': true,
  'sports_coverage_v92': true,
  AppConstants.keyPaletteId: 'classic_tv',
  AppConstants.keyTime24h: false,
  AppConstants.keyLanguage: 'en',
  AppConstants.keyShowResumePill: true,
  AppConstants.keyPlaybackBuffer: 'auto',
};

const _restoredValues = {
  AppConstants.keyPaletteId: 'light',
  AppConstants.keyTime24h: true,
  AppConstants.keyLanguage: 'fr',
  AppConstants.keyShowResumePill: false,
  AppConstants.keyPlaybackBuffer: 'steady',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    await L10n.apply('en');
    LiveResumeHint.pillEnabled.value = true;
    applyPlaybackBufferPreset('auto');
  });

  test('a restored backup reaches the running settings without a restart',
      () async {
    final temp =
        await Directory.systemTemp.createTemp('streamsports-reload-test-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({..._oldPrefs});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    await L10n.apply('en');
    expect(prefs.palette.id, 'classic_tv');
    expect(prefs.use24h, isFalse);
    expect(L10n.code, 'en');
    expect(LiveResumeHint.pillEnabled.value, isTrue);

    final file = File('${temp.path}${Platform.pathSeparator}'
        '${BackupService.prefix}20260101-000000-000${BackupService.suffix}');
    await file.writeAsString(jsonEncode({
      'format': 1,
      'app': '',
      'createdAt': '2026-01-01T00:00:00.000Z',
      'values': _restoredValues,
    }));
    await BackupService.restore(
      storage,
      BackupFile(path: file.path, createdAt: DateTime(2026), bytes: 1),
    );
    await prefs.reloadAfterReplace();

    expect(prefs.palette.id, 'light');
    expect(prefs.use24h, isTrue);
    expect(L10n.code, 'fr');
    expect(LiveResumeHint.pillEnabled.value, isFalse);
    expect(mainPlayerBufferPolicy?.bufferForPlaybackMs, 6000);
  });
}
