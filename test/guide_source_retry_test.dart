import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a guide that failed is retried alone, and only once it is fixed',
      () async {
    final harness = await _Harness.start();
    final epg = harness.epg;

    await http.runWithClient(() async {
      await epg.refreshAll();
      expect(epg.getCurrentProgram('good')?.title, 'Live good');
      expect(epg.getCurrentProgram('bad'), isNull);
      expect(epg.failedSources.keys, ['https://example.invalid/bad'],
          reason: 'only the guide that failed is queued for its own retry');
      expect(epg.guideRefreshLabel, isNull);

      // The retry fetches the failed guide and nothing else: rescuing one
      // broken feed must not cost the provider a second download.
      harness.requests.clear();
      harness.badHealthy = true;
      await epg.retryFailedSources();
      expect(harness.requests, ['/bad']);
      expect(epg.failedSources, isEmpty);
      expect(epg.getCurrentProgram('bad')?.title, 'Live bad');
      expect(epg.error, isNull);
    }, () => harness.client);
  });

  test('a supplementary failure never queues a healthy guide for a retry',
      () async {
    final harness = await _Harness.start(supplementFails: true, badHealthy: true);
    final epg = harness.epg;

    await http.runWithClient(() async {
      await epg.refreshAll();
      expect(epg.getCurrentProgram('good')?.title, 'Live good');
      // The supplement failed, but it is not a playlist guide: it keeps its own
      // schedule and must not sit in the retry queue, or the queue would keep
      // the timer alive for something the retry can never download.
      expect(epg.failedSources, isEmpty);
      expect(harness.requests.where((p) => p == '/supplement'), hasLength(1));
      expect(epg.guideRefreshLabel, isNull);

      // Nothing to retry, so nothing is downloaded again — in particular the
      // healthy playlist guide is not refetched to rescue the supplement.
      harness.requests.clear();
      await epg.retryFailedSources();
      expect(harness.requests, isEmpty,
          reason: 'a healthy guide must not be re-downloaded by the retry');
      expect(harness.requests.where((p) => p == '/good'), isEmpty);
    }, () => harness.client);
  });

  test('a retry of a failed playlist guide skips the successful supplements',
      () async {
    final harness = await _Harness.start();
    final epg = harness.epg;

    await http.runWithClient(() async {
      await epg.refreshAll();
      expect(epg.failedSources.keys, ['https://example.invalid/bad']);
      expect(harness.requests.where((p) => p == '/supplement'), hasLength(1),
          reason: 'the first refresh does fetch the supplement once');

      // Rescuing the failed primary must not drag the supplement along again.
      harness.requests.clear();
      harness.badHealthy = true;
      await epg.retryFailedSources();
      expect(harness.requests, ['/bad'],
          reason: 'a retry downloads the failed guide only');
      expect(harness.requests.where((p) => p == '/supplement'), isEmpty);
      expect(harness.requests.where((p) => p == '/good'), isEmpty);
    }, () => harness.client);
  });
}

/// One EpgService over a temp database, with two playlist guides (`/good`,
/// `/bad`) and one supplementary guide (`/supplement`).
class _Harness {
  _Harness._(this.epg, this.dir);

  final EpgService epg;
  final Directory dir;
  final MethodChannel messenger = const MethodChannel(
      'plugins.flutter.io/path_provider');

  final requests = <String>[];
  bool badHealthy = false;

  static Future<_Harness> start(
      {bool supplementFails = false, bool badHealthy = false}) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = await Directory.systemTemp.createTemp('guide-retry-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final epg = EpgService(storage);
    final harness = _Harness._(epg, dir);
    harness.badHealthy = badHealthy;
    addTearDown(() async {
      epg.dispose();
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'), null);
      await databaseFactory.deleteDatabase('${dir.path}/vesper_epg.db');
      await dir.delete(recursive: true);
    });
    epg.startAutoRefresh(360, () => const [
          EpgSource(url: 'https://example.invalid/good', knownChannelIds: {
            'good'
          }),
          EpgSource(url: 'https://example.invalid/bad', knownChannelIds: {
            'bad'
          }),
        ]);
    epg.supplementarySources = () async => [
          const EpgSource(
              url: 'https://example.invalid/supplement',
              knownChannelIds: {'supplement'}),
        ];
    harness.supplementFails = supplementFails;
    return harness;
  }

  bool supplementFails = false;

  http.Client get client => MockClient((request) async {
        final path = request.url.path;
        requests.add(path);
        if (path == '/supplement' && supplementFails) {
          return http.Response('unavailable', 503);
        }
        if (path == '/bad' && !badHealthy) {
          return http.Response('unavailable', 503);
        }
        return http.Response(_xml(path.substring(1)), 200);
      });

  static String _xml(String id) {
    final now = DateTime.now().toUtc();
    String stamp(DateTime d) =>
        '${d.toIso8601String().replaceAll(RegExp(r'[-:T]'), '').substring(0, 14)} +0000';
    return '<tv><programme channel="$id" '
        'start="${stamp(now.subtract(const Duration(hours: 1)))}" '
        'stop="${stamp(now.add(const Duration(hours: 1)))}">'
        '<title>Live $id</title></programme></tv>';
  }
}
