import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/utils/constants.dart';

/// AUD-006: a configuration replacement (backup restore or device transfer)
/// must not leave the device with a mix of old and new settings when a write
/// fails or the process dies part-way through.
Future<StorageService> _storage(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues({
    'iptv_classic_layout_v1': true,
    'iptv_library_tabs_v1': true,
    'iptv_multiview_v1': true,
    'sports_coverage_v92': true,
    ...values,
  });
  final storage = StorageService();
  await storage.init();
  return storage;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a failed write rolls every key back to the old configuration',
      () async {
    final storage = await _storage({
      AppConstants.keyPaletteId: 'classic_tv',
      AppConstants.keyLanguage: 'en',
      AppConstants.keyFavorites: ['old'],
      AppConstants.keyShownGroups: ['Sports'],
    });
    final before = storage.rawPreferences();

    var writes = 0;
    storage.debugBeforeReplaceWrite = (key, value) {
      writes++;
      if (writes == 2) throw StateError('Synthetic disk failure');
    };
    await expectLater(
      storage.replaceRawPreferences(
        {
          AppConstants.keyPaletteId: 'light',
          AppConstants.keyLanguage: 'fr',
          AppConstants.keyFavorites: ['new'],
        },
        remove: [AppConstants.keyShownGroups],
      ),
      throwsStateError,
    );

    // The first key was already written and the removal already happened;
    // both are back to the snapshot, and the staged marker is gone.
    expect(storage.rawPreferences(), before);
    expect(
        storage.rawPreferences().containsKey(StorageService.pendingReplaceKey),
        isFalse);
  });

  test('an unsupported value is refused before anything is written', () async {
    final storage = await _storage({AppConstants.keyPaletteId: 'classic_tv'});
    final before = storage.rawPreferences();

    await expectLater(
      storage.replaceRawPreferences(
        {
          AppConstants.keyPaletteId: 'light',
          AppConstants.keyFavorites: {'not': 'a list of strings'},
        },
        remove: [AppConstants.keyPaletteId],
      ),
      throwsArgumentError,
    );

    expect(storage.rawPreferences(), before);
  });

  test('an interrupted replacement is finished on the next launch', () async {
    // The process died after staging the replacement and writing one key.
    final staged = jsonEncode({
      'values': {
        AppConstants.keyPaletteId: 'light',
        AppConstants.keyLanguage: 'fr',
        AppConstants.keyFavorites: ['restored'],
      },
      'remove': [AppConstants.keyShownGroups],
    });
    SharedPreferences.setMockInitialValues({
      'iptv_classic_layout_v1': true,
      'iptv_library_tabs_v1': true,
      'iptv_multiview_v1': true,
      'sports_coverage_v92': true,
      AppConstants.keyPaletteId: 'classic_tv',
      AppConstants.keyLanguage: 'en',
      AppConstants.keyFavorites: ['half-written'],
      AppConstants.keyShownGroups: ['Sports'],
      StorageService.pendingReplaceKey: staged,
    });

    final storage = StorageService();
    await storage.init();

    expect(storage.getPaletteId(), 'light');
    expect(storage.getLanguage(), 'fr');
    expect(storage.getFavorites(), {'restored'});
    expect(storage.rawPreferences().containsKey(AppConstants.keyShownGroups),
        isFalse);
    expect(storage.rawPreferences().containsKey(StorageService.pendingReplaceKey),
        isFalse);
  });
}
