import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/playlist_profile.dart';
import 'package:nox_iptv/models/xtream_category.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/live_category_probe.dart';
import 'package:nox_iptv/services/playlist_session.dart';
import 'package:nox_iptv/services/storage_service.dart';

/// Cache files in memory: the probe only ever reads and writes those.
class _MemoryCache extends StorageService {
  final files = <String, String>{};

  @override
  Future<void> writeCacheFile(String name, String content) async =>
      files[name] = content;

  @override
  Future<String?> readCacheFile(String name) async => files[name];

  @override
  Future<void> deleteCacheFile(String name) async => files.remove(name);
}

/// Answers the probe's one network call from a field, and records what it was
/// asked, so the rotation is observable.
class _ProbeSession extends PlaylistSession {
  _ProbeSession({
    required super.profile,
    required super.storage,
    Set<String> Function()? favoriteIds,
  }) : super(
          catalogDb: CatalogDatabase(),
          favoriteIds: favoriteIds ?? () => const <String>{},
          favoriteSeriesIds: () => const <String>{},
          onNotify: () {},
        );

  LiveProbeAnswer? answer;
  final asked = <String>[];

  @override
  Future<LiveProbeAnswer?> peekLiveCategory(LiveProbeRequest request) async {
    asked.add(request.categoryId);
    return answer;
  }
}

PlaylistProfile _panel() => PlaylistProfile(
      id: 'p',
      name: 'Panel',
      mode: 'xtream',
      createdAt: DateTime(2026),
      sortOrder: 0,
    );

Channel _channel(String rawId, String group, {String? name}) => Channel(
      id: 'p::$rawId',
      rawId: rawId,
      playlistId: 'p',
      name: name ?? rawId,
      group: group,
      url: 'https://example.invalid/live/$rawId.ts',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a signature ignores order and notices an add, a rename and a removal',
      () {
    final a = _channel('1', 'NFL', name: 'SF vs NYG');
    final b = _channel('2', 'NFL', name: 'RedZone');

    expect(liveCategorySignature([a, b]), liveCategorySignature([b, a]),
        reason: 'The panel\'s listing order is not a change');
    expect(liveCategorySignature([a, b]),
        isNot(liveCategorySignature([a, b, _channel('3', 'NFL')])));
    expect(liveCategorySignature([a, b]),
        isNot(liveCategorySignature([a, _channel('2', 'NFL', name: 'Other')])));
    expect(liveCategorySignature([a, b]), isNot(liveCategorySignature([a])));
  });

  test('the first probe compares against what is held, then goes quiet',
      () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(profile: _panel(), storage: cache);
    session.liveCategories = [XtreamCategory(id: '1', name: 'NFL')];
    session.liveChannels = [_channel('1', 'NFL')];
    session.answer = LiveProbeAnswer(
      categoryId: '1',
      categoryNames: {'1': 'NFL'},
      channels: [_channel('1', 'NFL'), _channel('2', 'NFL')],
    );

    // No index yet, so it is built from the installed channels: a panel that
    // already moved on is picked up on the first check rather than the second.
    final result = await session.probeLiveCategory();

    expect(result, isNotNull);
    expect(result!.changed, isTrue);
    expect(session.liveChannels, hasLength(2));

    final next = await session.probeLiveCategory();
    expect(next!.changed, isFalse,
        reason: 'The merge recorded what the panel said, so the next check is '
            'a no-op rather than a second download');
    expect(session.liveChannels, hasLength(2));
  });

  test('a channel added to the probed category is merged, not downloaded',
      () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(
        profile: _panel(), storage: cache, favoriteIds: () => {'p::2'});
    session.liveCategories = [XtreamCategory(id: '1', name: 'NFL')];
    session.liveChannels = [_channel('1', 'NFL')];
    session.answer = LiveProbeAnswer(
        categoryId: '1', categoryNames: {'1': 'NFL'}, channels: [_channel('1', 'NFL')]);
    await session.probeLiveCategory();

    session.answer = LiveProbeAnswer(
      categoryId: '1',
      categoryNames: {'1': 'NFL'},
      channels: [_channel('1', 'NFL'), _channel('2', 'NFL', name: 'SF vs NYG')],
    );
    final result = await session.probeLiveCategory();

    expect(result!.changed, isTrue);
    expect(result.added, 1);
    expect(result.removed, 0);
    expect(session.liveChannels.map((c) => c.name).toList(),
        ['1', 'SF vs NYG'],
        reason: 'The whole channel list was not fetched to get this one');
    expect(session.liveChannels.last.isFavorite, isTrue,
        reason: 'A merged channel carries the same viewer stamps as an install');
    expect(cache.files.keys.any((key) => key.startsWith('xtream_live_channels')),
        isTrue,
        reason: 'The change is on disk, so the next launch starts from it');
  });

  test('each probe asks the next category', () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(profile: _panel(), storage: cache);
    session.liveCategories = [
      XtreamCategory(id: '1', name: 'NFL'),
      XtreamCategory(id: '2', name: 'NBA'),
    ];
    session.liveChannels = [_channel('1', 'NFL')];
    session.answer = const LiveProbeAnswer(
        categoryId: '1', categoryNames: {'1': 'NFL', '2': 'NBA'}, channels: []);

    await session.probeLiveCategory();
    await session.probeLiveCategory();
    await session.probeLiveCategory();

    expect(session.asked, ['1', '2', '1'],
        reason: 'One category per check, rotating, so every category gets a turn');
  });

  test('a new category is left to a full live fetch', () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(profile: _panel(), storage: cache);
    session.liveCategories = [XtreamCategory(id: '1', name: 'NFL')];
    session.liveChannels = [_channel('1', 'NFL')];
    session.answer = LiveProbeAnswer(
        categoryId: '1', categoryNames: {'1': 'NFL'}, channels: [_channel('1', 'NFL')]);
    await session.probeLiveCategory();

    session.answer = LiveProbeAnswer(
      categoryId: '1',
      categoryNames: {'1': 'NFL', '9': 'Game day'},
      channels: [_channel('1', 'NFL')],
    );
    final result = await session.probeLiveCategory();

    expect(result!.categoriesChanged, isTrue);
    expect(result.changed, isFalse,
        reason: 'A category the app does not have cannot be merged into it');
    expect(session.liveChannels, hasLength(1));
  });

  test('a rebuild keeps the rotation where it was', () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(profile: _panel(), storage: cache);
    final categories = [
      XtreamCategory(id: '1', name: 'NFL'),
      XtreamCategory(id: '2', name: 'NBA'),
    ];
    // Landing on the second category, as a session does after one probe.
    cache.files['xtream_live_probe_p'] =
        '{"cursor":1,"signatures":{"1":"1:aa"},"names":{"1":"NFL","2":"NBA"}}';

    await session.rebuildLiveProbeIndex(
        [_channel('1', 'NFL'), _channel('2', 'NBA')], categories);

    final written = LiveProbeIndex.tryParse(cache.files['xtream_live_probe_p']!)!;
    expect(written.cursor, 1,
        reason: 'A rebuild after a cache restore must not drag the rotation '
            'back to the first category on every launch');
    expect(written.signatures['1'], isNot('1:aa'),
        reason: 'The signatures are what the rebuild is for');
  });

  test('an unreadable index is rebuilt rather than fatal', () async {
    final cache = _MemoryCache();
    await cache.init();
    final session = _ProbeSession(profile: _panel(), storage: cache);
    session.liveCategories = [XtreamCategory(id: '1', name: 'NFL')];
    session.liveChannels = [_channel('1', 'NFL')];
    cache.files['xtream_live_probe_p'] = 'not json';
    session.answer = LiveProbeAnswer(
        categoryId: '1', categoryNames: {'1': 'NFL'}, channels: [_channel('1', 'NFL')]);

    final result = await session.probeLiveCategory();

    expect(result, isNotNull);
    expect(result!.changed, isFalse);
  });
}
