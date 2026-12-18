import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/epg_program.dart';
import '../models/sports.dart';
import '../models/sports_progress.dart';
import '../utils/bounded_index_cache.dart';
import '../utils/channel_name_matching.dart';
import '../utils/combat_sports.dart';
import '../utils/endurance_racing.dart';
import '../utils/stable_hash.dart';
import '../utils/extended_sports.dart';
import '../utils/formula_one.dart';
import '../utils/epg_timeline.dart';
import '../utils/guide_read_tracker.dart';
import '../utils/motorsport_coverage.dart';
import '../utils/sports_date_matcher.dart';
import '../utils/sports_guide_coverage.dart';
import '../utils/sports_language.dart';
import '../utils/sports_team_vocabulary.dart';
import '../utils/sports_programme_time_index.dart';
import '../utils/sports_title_matcher.dart';
import 'epg_service.dart';
import 'playlist_manager.dart';
import 'sports_channel_text_cache.dart';
import 'sports_match_disk_cache.dart';
import 'sports_match_inputs.dart';
import 'sports_replay_service.dart';
import 'sports_work_queue.dart';
import 'storage_service.dart';

part 'sports_matching_worker.dart';
part 'sports_guide_discovery.dart';
part 'sports_programme_index.dart';

class _GuideQuery {
  const _GuideQuery(this.generation, this.from, this.to, this.terms,
      this.result, this.fetchedAt);
  final Object generation;
  final DateTime from, to, fetchedAt;
  final Set<String> terms;
  final Future<List<EpgProgram>> result;
}

/// Why a channel was suggested for a game — shown next to it so the user
/// can judge a match at a glance.
enum MatchReason {
  pick,

  /// A saved team feed (a Team mapping): the viewer's standing answer for every
  /// game with that team. Ranked just below an explicit pick and above any
  /// evidence scoring, and emitted without scoring the fixture at all.
  teamFeed,
  name,
  guide,
  network,
  listing,
  tournament,
  league,
  sport,

  /// The channel's own category is this league (or, where the league allows
  /// sport-only suggestions, this sport) — a known feed, not a guess about a
  /// single programme in the guide.
  category
}

extension MatchReasonLabel on MatchReason {
  String get shortLabel => switch (this) {
        MatchReason.pick => tr('Your pick'),
        MatchReason.teamFeed => tr('Team channel'),
        MatchReason.name => tr('Event name'),
        MatchReason.guide => tr('EPG match'),
        MatchReason.tournament => tr('Tournament coverage'),
        MatchReason.network => tr('Broadcaster'),
        MatchReason.listing => 'Event TV listing',
        MatchReason.league => tr('Possible league channel'),
        MatchReason.sport => tr('Possible sport channel'),
        MatchReason.category => tr('Sport category feed'),
      };
  String get label => switch (this) {
        MatchReason.pick => tr('Your pick'),
        MatchReason.teamFeed => tr('Team channel'),
        MatchReason.name => tr('Found by its name'),
        MatchReason.guide => tr('Found in the guide'),
        MatchReason.network => tr('Listed broadcaster'),
        MatchReason.listing => 'Event TV listing',
        MatchReason.tournament => tr('Tournament coverage'),
        MatchReason.league => tr('Possible league channel'),
        MatchReason.sport => tr('Possible sport channel'),
        MatchReason.category => tr('Sport category feed'),
      };
}

class ChannelMatch {
  const ChannelMatch(this.channel, this.reason, this.score,
      {this.detail, this.programme, this.supportingBroadcasts = const []});
  final Channel channel;
  final MatchReason reason;
  final int score;
  final List<String> supportingBroadcasts;

  /// Guide program title / network name that produced the match.
  final String? detail;
  final EpgProgram? programme;

  /// Ordering weight for the *kind* of evidence, independent of [score].
  /// An event named by the channel itself outranks a program in the guide,
  /// and a guide slot that names this fixture outranks a channel that merely
  /// sits in a league or sport category: the category is a guess about a whole
  /// league, so it cannot beat evidence about this one game. [score] only
  /// orders matches within a rank.
  int get evidenceRank => switch (reason) {
        MatchReason.pick => 0,
        MatchReason.teamFeed => 1,
        MatchReason.name => 2,
        // A broadcaster the scoreboard names is event-specific evidence, so it
        // outranks a channel that merely sits in a league/sport category.
        MatchReason.network || MatchReason.listing => 3,
        MatchReason.guide => 4,
        MatchReason.category => 5,
        // Possible coverage keeps its own score order: a dedicated tournament
        // feed is still a better guess than a generic sport channel.
        MatchReason.sport || MatchReason.league || MatchReason.tournament => 6,
      };

  /// Event-specific evidence, as opposed to general coverage suggestions.
  bool get isConfident => switch (reason) {
        MatchReason.pick ||
        MatchReason.teamFeed ||
        MatchReason.name ||
        MatchReason.category ||
        MatchReason.guide ||
        MatchReason.network ||
        MatchReason.listing =>
          true,
        _ => false,
      };

  /// Evidence strong enough to leave alone while its programme runs: the
  /// picker's "High confidence" rows plus a saved pick. Deliberately
  /// narrower than [isConfident], which also counts the "Likely"
  /// broadcaster/listing rows that still earn a five-minute recheck.
  bool get isStickyEvidence => switch (reason) {
        MatchReason.pick ||
        MatchReason.teamFeed ||
        MatchReason.guide ||
        MatchReason.name ||
        MatchReason.category =>
          true,
        _ => false,
      };
}

class ChannelSearchResult {
  const ChannelSearchResult(this.channel,
      {this.match, this.programme, this.programmeSearchHit = false});
  final Channel channel;
  final ChannelMatch? match;
  final EpgProgram? programme;

  /// True only when programme text contributed to this manual search result.
  /// Retained event evidence alone is not a match for the typed search query.
  final bool programmeSearchHit;
}

/// The user's own game -> channel choices, per viewer. A pick for one game
/// (`events`) wins over a pick for a team (`teams`, "always use TSN 1 for
/// the Canadiens"). Event-named channels are renumbered by providers every
/// day, so those are only ever remembered for the one game.
class SportsChannelPicks
    implements SportsMatchPicks, SportsMatchRejections, SportsMatchTeamFeeds {
  @override
  String? teamFeedFor(SportsGame game, SportsTeam team) =>
      teams[teamKey(game, team)];

  SportsChannelPicks._(this._storage, this._events, this.teams, this._rejected);

  factory SportsChannelPicks.load(StorageService storage) {
    final events = <String, _EventPick>{};
    final teams = <String, String>{};
    final rejected = <String, Map<String, int>>{};
    final raw = storage.getSportsChannelPicks();
    if (raw != null) {
      try {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        final cutoff = DateTime.now()
            .subtract(const Duration(days: 7))
            .millisecondsSinceEpoch;
        (m['events'] as Map<String, dynamic>? ?? {}).forEach((k, v) {
          final p =
              _EventPick((v as Map)['c'] as String, (v['t'] as num).toInt());
          if (p.savedAtMs > cutoff) events[k] = p;
        });
        final now = DateTime.now().millisecondsSinceEpoch;
        for (final entry in (m['rejected'] as Map<String, dynamic>? ?? {})
            .entries
            .take(128)) {
          final active = <String, int>{};
          for (final decision in (entry.value as Map).entries.take(64)) {
            if (decision.value is int &&
                decision.value > now &&
                decision.value <=
                    now + const Duration(hours: 12).inMilliseconds) {
              active[decision.key as String] = decision.value as int;
            }
          }
          if (active.isNotEmpty) rejected[entry.key] = active;
        }
        (m['teams'] as Map<String, dynamic>? ?? {})
            .forEach((k, v) => teams[k] = v as String);
      } catch (_) {
        // Corrupt prefs read back as "no picks", like the other JSON prefs.
      }
    }
    return SportsChannelPicks._(storage, events, teams, rejected);
  }

  final StorageService _storage;
  final Map<String, _EventPick> _events;
  final Map<String, String> teams;
  final Map<String, Map<String, int>> _rejected;
  @override
  int decisionsRevision = 0;
  static String _decisionScope(SportsGame g) =>
      '${eventKey(g)}:${g.start.millisecondsSinceEpoch}';
  @override
  Set<String> rejectedKeysFor(SportsGame game) {
    final decisions = _rejected[_decisionScope(game)];
    if (decisions == null) return const {};
    final now = DateTime.now().millisecondsSinceEpoch;
    final count = decisions.length;
    decisions.removeWhere((_, until) => until <= now);
    if (decisions.length != count) decisionsRevision++;
    return decisions.keys.toSet();
  }

  Future<void> rejectForGame(
      SportsGame game, Channel channel, EpgProgram? programme) {
    _reloadBeforeEdit();
    final now = DateTime.now();
    final limit = now.add(programme == null
        ? const Duration(hours: 1)
        : const Duration(hours: 12));
    final until = programme != null && programme.stop.isBefore(limit)
        ? programme.stop
        : limit;
    if (!until.isAfter(now)) return Future.value();
    final decisions = _rejected.putIfAbsent(_decisionScope(game), () => {});
    decisions[sportsRejectionKey(channel.id, programme)] =
        until.millisecondsSinceEpoch;
    while (decisions.length > 64) {
      decisions.remove(decisions.keys.first);
    }
    while (_rejected.length > 128) {
      _rejected.remove(_rejected.keys.first);
    }
    if (_events[eventKey(game)]?.channelId == channel.id) {
      _events.remove(eventKey(game));
    }
    return _save();
  }

  Future<void> restoreForGame(
      SportsGame game, Channel channel, EpgProgram? programme) {
    _reloadBeforeEdit();
    _rejected[_decisionScope(game)]
        ?.remove(sportsRejectionKey(channel.id, programme));
    return _save();
  }

  static String eventKey(SportsGame g) => '${g.league.id}:${g.id}';
  static String teamKey(SportsGame g, SportsTeam t) => '${g.league.id}:${t.id}';

  /// Event sports' "always for this series" pick (Sky Sports F1 for every
  /// F1 session). Stored with the team picks, under an empty team id.
  static String seriesKey(SportsGame g) => '${g.league.id}:*';

  /// Channel id the user chose for [g], game pick first, then either team
  /// (event sports: the series).
  @override
  String? channelIdFor(SportsGame g) =>
      _events[eventKey(g)]?.channelId ??
      (g.league.kind != SportsKind.team
          ? teams[seriesKey(g)]
          : teams[teamKey(g, g.first)] ?? teams[teamKey(g, g.second)]);

  /// A pick saved for this fixture only: not a team or series mapping.
  String? gamePickFor(SportsGame game) => _events[eventKey(game)]?.channelId;

  Future<void> pickForSeries(SportsGame g, String channelId) {
    _reloadBeforeEdit();
    teams[seriesKey(g)] = channelId;
    _events.remove(eventKey(g));
    return _save();
  }

  Future<void> pickForGame(SportsGame g, String channelId) {
    _reloadBeforeEdit();
    _events[eventKey(g)] =
        _EventPick(channelId, DateTime.now().millisecondsSinceEpoch);
    return _save();
  }

  Future<void> pickForTeam(SportsGame g, SportsTeam t, String channelId) {
    _reloadBeforeEdit();
    teams[teamKey(g, t)] = channelId;
    // A fresh team pick should win over an older pick for this game.
    _events.remove(eventKey(g));
    return _save();
  }

  // ------------------------------------------------------------------
  // Team channels without a fixture.
  //
  // The "Team mapping" exercise (docs/superpowers/specs/
  // 2026-12-04-team-channel-mapping-design.md) writes what "Always for the
  // 49ers" writes, but it has no game to read a league and team from, and it
  // applies a whole league at once. Same map, same keys, same one save per
  // action, so `channelIdFor` and the sync merge need no change.

  /// Team id → channel id for [leagueId], ignoring the series entry
  /// (`leagueId:*`) and every other league. The mapping screen's "already
  /// mapped" state.
  Map<String, String> feedsOf(String leagueId) {
    final prefix = '$leagueId:';
    final out = <String, String>{};
    for (final entry in teams.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final teamId = entry.key.substring(prefix.length);
      if (teamId == '*' || teamId.isEmpty) continue;
      out[teamId] = entry.value;
    }
    return out;
  }

  /// Every saved "always" choice, exactly as keyed: team channels
  /// (`league:team`), series channels (`league:*`) and the NFL RedZone pick.
  /// The mapping screen lists them all without knowing the three key shapes.
  Map<String, String> allFeeds() => Map<String, String>.of(teams);

  /// Applies a whole league's mapping in one write. [byTeamKey] uses the same
  /// `leagueId:teamId` keys [teamKey] produces; an empty channel id removes
  /// the row instead of storing a mapping to nothing.
  ///
  /// Game picks for those teams are left alone: a mapping has no fixture, and
  /// an explicit game pick already outranks a team feed in [channelIdFor].
  Future<void> setTeamFeeds(Map<String, String> byTeamKey) {
    _reloadBeforeEdit();
    for (final entry in byTeamKey.entries) {
      if (entry.value.isEmpty) {
        teams.remove(entry.key);
      } else {
        teams[entry.key] = entry.value;
      }
    }
    return _save();
  }

  /// Removes exactly [teamKeys] — a whole list, one league or one row — and
  /// nothing else. Game picks (`events`) and this TV's rejections keep their
  /// contents, and the RedZone pick survives unless its own key is named.
  Future<void> clearTeamFeeds(Set<String> teamKeys) {
    _reloadBeforeEdit();
    for (final key in teamKeys) {
      teams.remove(key);
    }
    return _save();
  }

  /// The NFL RedZone pill's chosen channel (hold the pill). Stored with the
  /// team picks under a key no league/team id can produce; null = automatic.
  static const _redZoneKey = 'redzone';

  /// The RedZone entry's key in [allFeeds], so a list of saved mappings can
  /// name it without knowing this string.
  static const String redZoneKey = _redZoneKey;
  String? get redZoneChannelId => teams[_redZoneKey];

  Future<void> setRedZone(String? channelId) {
    _reloadBeforeEdit();
    if (channelId == null) {
      teams.remove(_redZoneKey);
    } else {
      teams[_redZoneKey] = channelId;
    }
    return _save();
  }

  Future<void> clearFor(SportsGame g) {
    _reloadBeforeEdit();
    _events.remove(eventKey(g));
    _rejected.remove(_decisionScope(g));
    final c = teams[teamKey(g, g.first)];
    final d = teams[teamKey(g, g.second)];
    if (c != null) teams.remove(teamKey(g, g.first));
    if (d != null) teams.remove(teamKey(g, g.second));
    teams.remove(seriesKey(g));
    return _save();
  }

  // Separate Sports routes can retain older pick objects. Read the shared
  // preference immediately before editing, including removals, so a later
  // save cannot discard another route's choice or resurrect a cleared one.
  // SharedPreferences updates its memory synchronously before persisting.
  void _reloadBeforeEdit() {
    decisionsRevision++;
    final latest = SportsChannelPicks.load(_storage);
    _events
      ..clear()
      ..addAll(latest._events);
    teams
      ..clear()
      ..addAll(latest.teams);
    _rejected
      ..clear()
      ..addAll(latest._rejected);
  }

  Future<void> _save() => _storage.setSportsChannelPicks(jsonEncode({
        'events': _events
            .map((k, v) => MapEntry(k, {'c': v.channelId, 't': v.savedAtMs})),
        'teams': teams,
        'rejected': _rejected,
      }));
}

class _EventPick {
  const _EventPick(this.channelId, this.savedAtMs);
  final String channelId;
  final int savedAtMs;
}

/// Lower-case, accent-free, punctuation as spaces, single-spaced and padded
/// with a space each side — so `' red wings '` matches a whole phrase and
/// never the inside of another word.
String sportsNormalize(String s) => normalizeSportsName(s);

// "Bruins @ Leafs" is a fixture; "Tennis @ Oct 22" is a date label.
// Keep this separate from general search/canonical channel normalization.
final _fixtureAt = RegExp(
    r'\s*@(?!\s*(?:(?:(?:mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\s+)?(?:\d|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s*\d)))\s*',
    caseSensitive: false);

// Keep a useful working set across regional copies without retaining a whole
// guide. The character budget bounds long synopses as well as entry count.
class _SportsTextCache<K, V> {
  _SportsTextCache({this.budget = 1024 * 1024});
  final int budget;
  final _rows = <K, (V, int)>{};
  int _units = 0;
  V? operator [](K key) => _rows[key]?.$1;
  void put(K key, V value, int cost) {
    if (cost > budget) return;
    final previous = _rows.remove(key);
    if (previous != null) _units -= previous.$2;
    while (
        _rows.isNotEmpty && (_rows.length >= 8192 || _units + cost > budget)) {
      // Amortised eviction: don't repeatedly scan the Map's deleted prefix.
      for (final oldest in _rows.keys.take(512).toList(growable: false)) {
        _units -= _rows.remove(oldest)!.$2;
      }
    }
    _rows[key] = (value, cost);
    _units += cost;
  }
}

final _fixtureTextCache = _SportsTextCache<String, String>();
final _nameApostrophe = RegExp(sportsJoiningApostrophePattern);
final _fixtureLabelBoundary = RegExp(r'\||(?<!\d):(?!\d)|:(?=\s)');
final _spacedFixtureDash = RegExp(r'\s+[-–—]\s+');
final _fixtureFormatting = RegExp(r"[@|:'’]|\s[-–—]\s");
String _playerText(String text) =>
    sportsNormalize(text.replaceAll(_nameApostrophe, ''));

String _fixtureText(String text) {
  final cached = _fixtureTextCache[text];
  if (cached != null) return cached;
  final language = sportsLanguageText(text);
  final value = _fixtureFormatting.hasMatch(language)
      ? _structuredFixtureText(language)
      : sportsNormalize(language);
  // Regional/quality copies repeat the same programme thousands of times.
  // Bound retained text, including unexpectedly large provider titles.
  if (text.length <= 1024) {
    _fixtureTextCache.put(text, value, text.length + value.length);
  }
  return value;
}

String _structuredFixtureText(String text) {
  final fixture =
      (text.contains('@') ? text.replaceAll(_fixtureAt, ' vs ') : text)
          .replaceAll(_nameApostrophe, '');
  // Preserve label boundaries and spaced matchup separators without splitting
  // times or hyphenated surnames. These markers are never search keywords.
  final parts = fixture
      .split(_fixtureLabelBoundary)
      .where((part) => part.trim().isNotEmpty)
      .map((part) => part
          .split(_spacedFixtureDash)
          .where((part) => part.trim().isNotEmpty)
          .map(sportsNormalize)
          .join('~'));
  return parts.isEmpty ? ' ' : parts.join('|');
}

/// A listing's searchable text: its title and the start of its synopsis.
///
/// The synopsis is where a provider usually names the network ("... (CBSSN)"),
/// so searching the network the event is listed on reaches the channel that
/// carries it — the same evidence the live guide's own search reads.
///
/// Lowercased but not normalized: the searched words already are, and cleaning
/// punctuation out of a paragraph for every channel in the catalogue on every
/// keystroke is not worth it on a TV box. The synopsis is bounded for the same
/// reason.
String _listingText(EpgProgram programme) {
  final description = programme.description;
  final synopsis = description == null || description.length <= 400
      ? (description ?? '')
      : description.substring(0, 400);
  return '${programme.title} $synopsis'.toLowerCase();
}

/// Streaming-only services ESPN lists that have no linear channel to find.
const Set<String> _streamingOnly = {
  'ESPN+',
  'PEACOCK',
  'PRIME VIDEO',
  'APPLE TV',
  'APPLE TV+',
  'PARAMOUNT+',
  'NETFLIX',
  'DAZN',
  'NFL+',
  'NBA LEAGUE PASS',
  'NHL.TV',
  'MLB.TV',
  'MAX',
  'YOUTUBE',
  'FUBO',
  'ESPN UNLMTD',
  'ACCNX',
  'ACC NETWORK EXTRA',
  'SECN+',
  'SEC NETWORK+',
  'SEC NETWORK +',
  'ESPN3',
  'B1G+',
  'BTN+',
  'BIG TEN PLUS',
  'COUPANGPLAY',
  'COUPANG PLAY',
  'K LEAGUE TV',
  'KLEAGUE TV',
};

const Set<String> _englishTags = {
  'us',
  'usa',
  'ca',
  'uk',
  'au',
  'aus',
  'nz',
  'en',
  'english'
};

/// Country/language tags providers put in channel names. Two-letter tags
/// only count as whole words (names are normalized and split on spaces).
const Set<String> _foreignTags = {
  'es',
  'se',
  'fi',
  'de',
  'fr',
  'nl',
  'it',
  'pt',
  'pl',
  'ru',
  'ar',
  'tr',
  'br',
  'mx',
  'dk',
  'no',
  'gr',
  'ro',
  'hu',
  'cz',
  'al',
  'rs',
  'hr',
  'bg',
  'espanol',
  'beisbol',
  'latino',
  'latam',
  'arabic',
  'francais',
};

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'sept': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

typedef _PickerAlternativesKey = ({
  int generation,
  String? catalogue,
  int revision,
  DateTime? updated,
  String evidence,
  String fixture,
});

/// Finds IPTV channels using local metadata, strongest evidence first:
/// saved picks; both opponents/event in a channel name or overlapping guide
/// entry; tournament coverage; league/broadcaster; dedicated sport channels.
/// Broad coverage remains explicitly labelled as a suggestion. Event slots
/// naming different opponents, stale dates and dummy headers are not fallbacks.
///
/// Build once per channel list ([prepare]), then [matchDay] per day shown.
class SportsChannelMatcher {
  SportsChannelMatcher(this._epg,
      {DateTime Function()? clock, SportsChannelTextCache? channelTextCache})
      : _clock = clock ?? DateTime.now,
        _channelTextCache = channelTextCache;
  final DateTime Function() _clock;
  SportsChannelTextCache? _channelTextCache;

  // The dedicated isolate does not render frames. Tiny UI-sized slices add
  // thousands of timer round trips there; keep yielding for messages, but
  // amortise that cost. Main-isolate callers retain the tighter frame budget.
  int get _workSliceMs => _epg is _WorkerGuide ? 16 : 4;

  static SportsChannelMatcher? _shared;

  /// Set once at startup from [DeviceMemoryService]. Memory-constrained
  /// devices (typical TV boxes) skip the second discovery isolate: its
  /// duplicate channel index is what tips a long first-open into memory
  /// pressure, which kills the worker and restarts the whole minute from
  /// zero. Single-worker matching returns the same results through the
  /// worker's own progressive discovery instead.

  /// One matcher for the whole app (Sports hub, live list, player side
  /// panel): its channel index and guide-scan cache then survive leaving
  /// Sports — a new one per visit re-indexed every channel and re-ran the
  /// guide scan each time the hub was reopened.
  static SportsChannelMatcher shared(EpgService epg) {
    final m = _shared;
    if (m != null && identical(m._epg, epg)) return m;
    m?.dispose();
    return _shared = SportsChannelMatcher.background(epg);
  }

  static bool lowMemoryDevice = false;

  /// True when the last guide sync could not read the guide store: its slice
  /// read timed out, or is cooling down after one. The snapshot it builds then
  /// holds only what was already in memory, so a pass over it has name
  /// evidence and nothing from the guide. Callers must not record such a pass
  /// as complete. The synchronous matcher reads the service directly, so it is
  /// never deferred.
  bool get guideSliceDeferred => false;

  factory SportsChannelMatcher.background(EpgService epg,
          {DateTime Function()? clock, String? cachePath}) =>
      _BackgroundSportsMatcher(epg,
          clock: clock,
          cachePath: cachePath,
          allowDiscoveryWorker: !lowMemoryDevice);

  static void disposeShared() {
    _shared?.dispose();
    _shared = null;
  }

  void dispose() {
    ++_pickerGeneration;
    _pickerAlternatives.clear();
    _pickerPending.clear();
    _pickerOrders.clear();
  }

  // Keep picker discovery outside the worker's idle lifetime. A closed dialog
  // stops observing the task, not the task itself, so reopening can reuse it.
  final _pickerAlternatives =
      <_PickerAlternativesKey, (DateTime, DateTime, List<ChannelMatch>)>{};
  final _pickerPending = <Object, Future<List<ChannelMatch>>>{};
  int _pickerGeneration = 0;

  // Presentation identities only: a manual choice must not reshuffle the menu.
  // Current evidence still supplies every row, so this cannot restore a removed
  // channel, expired programme or a rejected match. Nothing runs at startup.
  final _pickerOrders = <Object, (DateTime, List<String>)>{};
  List<ChannelMatch> keepPickerOrder(SportsGame game, List<ChannelMatch> rows,
      {String? selectedId}) {
    if (rows.isEmpty) return rows;
    final now = _clock();
    _pickerOrders.removeWhere((_, entry) =>
        now.isBefore(entry.$1) ||
        now.difference(entry.$1) >= const Duration(minutes: 15));
    final key = (
      _preparedFor,
      game.league.id,
      game.id,
      game.start,
      game.home.name,
      game.away.name
    );
    final remembered = _pickerOrders.remove(key);
    // Until a viewer makes a choice, enrichment still ranks stronger evidence
    // first. Once they start comparing channels, retain the order they saw.
    final previous = selectedId == null ? null : remembered;
    final ids = previous?.$2.toList() ?? <String>[];
    final seen = ids.toSet();
    final current = {for (final row in rows) row.channel.id: row};
    // A channel found through manual search may be absent from the old list.
    // Put it beside the original suggestion, keeping all known choices in order.
    if (previous != null &&
        selectedId != null &&
        current.containsKey(selectedId) &&
        seen.add(selectedId)) {
      ids.insert(ids.isEmpty ? 0 : 1, selectedId);
    }
    for (final row in rows) {
      if (seen.add(row.channel.id)) ids.add(row.channel.id);
    }
    final result = <ChannelMatch>[
      for (final id in ids)
        if (current[id] case final row?) row,
    ];
    _pickerOrders[key] = (now, ids.take(6000).toList(growable: false));
    while (_pickerOrders.length > 24 ||
        _pickerOrders.values.fold<int>(0, (n, e) => n + e.$2.length) > 6000) {
      _pickerOrders.remove(_pickerOrders.keys.first);
    }
    return result;
  }

  _PickerAlternativesKey _pickerKey(SportsGame game) => (
        generation: _pickerGeneration,
        catalogue: _preparedFor,
        revision: _epg.changeRevision,
        updated: _epg.lastUpdated,
        evidence:
            matchingIdentity(game, _WorkerPicks(const {}), includePick: false),
        fixture: jsonEncode(
            [game.league.id, game.id, game.home.name, game.away.name]),
      );

  List<ChannelMatch>? cachedPickerAlternatives(SportsGame game) {
    final now = _clock();
    _pickerAlternatives.removeWhere((_, entry) =>
        now.isBefore(entry.$1) ||
        now.difference(entry.$1) >= const Duration(minutes: 15));
    final key = _pickerKey(game);
    final entry = _pickerAlternatives[key];
    if (entry == null || !now.isBefore(entry.$2)) return null;
    _pickerAlternatives.remove(key);
    _pickerAlternatives[key] = entry;
    return entry.$3;
  }

  /// Retain discovered channel identities while evidence is refreshed. Expired
  /// programme text and confidence never survive a guide/fixture revision.
  List<ChannelMatch>? retainedPickerAlternatives(SportsGame game) {
    final fresh = cachedPickerAlternatives(game);
    if (fresh != null) return fresh;
    final key = _pickerKey(game);
    for (final previous in _pickerAlternatives.keys.toList().reversed) {
      if (previous.generation == key.generation &&
          previous.catalogue == key.catalogue &&
          previous.fixture == key.fixture) {
        return [
          for (final row in _pickerAlternatives[previous]!.$3)
            ChannelMatch(row.channel, MatchReason.sport, 0,
                detail: 'Previous suggestion · checking current guide'),
        ];
      }
    }
    return null;
  }

  Future<List<ChannelMatch>> loadPickerAlternatives(SportsGame game,
      {List<ChannelMatch> matches = const []}) {
    final cached = cachedPickerAlternatives(game);
    if (cached != null) return Future.value(cached);
    final key = _pickerKey(game);
    return _pickerPending.putIfAbsent(key, () async {
      final started = _clock();
      try {
        // Saved choices are applied by the picker, never retained as evidence
        // for a future visit after the viewer chooses a different channel.
        final rows = await Future<List<ChannelMatch>>.sync(() =>
            alternativesFor(game,
                matches: matches
                    .where((m) => m.reason != MatchReason.pick)
                    .toList()));
        final now = _clock();
        var until = started.add(const Duration(minutes: 3));
        void boundary(DateTime? at) {
          if (at != null && at.isAfter(started) && at.isBefore(until)) {
            until = at;
          }
        }

        final slice = Stopwatch()..start();
        for (var i = 0; i < rows.length; i++) {
          final row = rows[i];
          boundary(row.programme?.start);
          boundary(row.programme?.stop);
          boundary(_epg.getCurrentProgram(row.channel.epgId)?.stop);
          boundary(_epg.getNextProgram(row.channel.epgId)?.start);
          if (i % 128 == 0 && slice.elapsedMilliseconds >= 2) {
            await Future<void>.delayed(Duration.zero);
            slice.reset();
          }
        }
        final result = List<ChannelMatch>.unmodifiable(rows);
        if (key == _pickerKey(game) &&
            until.isAfter(now) &&
            result.length <= 6000) {
          _pickerAlternatives.removeWhere((k, _) =>
              k.generation == key.generation &&
              k.catalogue == key.catalogue &&
              k.fixture == key.fixture);
          _pickerAlternatives[key] = (now, until, result);
          while (_pickerAlternatives.length > 6 ||
              _pickerAlternatives.values
                      .fold<int>(0, (n, e) => n + e.$3.length) >
                  6000) {
            _pickerAlternatives.remove(_pickerAlternatives.keys.first);
          }
        }
        return result;
      } finally {
        _pickerPending.remove(key);
      }
    });
  }

  final SportsMatchGuide _epg;

  List<Channel> _channels = const [];
  List<String> _names = const [];
  // Provider names underneath renames, normalized like [_names] ('' when the
  // display name is already the provider's own). A rename must never blind
  // the matcher: retrieval consults these too in [_channelsNaming].
  List<String> _originalNames = const [];
  bool _hasOriginalNames = false;
  // Name-only facts, filled lazily and replaced with every channel index.
  // Dates, game state and current program evidence are checked separately.
  Uint8List _channelNameFlags = Uint8List(0);
  static const _nameChecked = 1, _nameIdle = 2, _nameReplay = 4;
  Map<String, List<int>> _tokenIndex = {};
  Map<String, List<int>> _byCanonical = {};
  Map<String, List<int>> _byEpgId = {};
  Map<String, int> _byId = {};
  Set<int> _excluded = {};
  final Map<int, _ChannelHints> _hints = {};
  final Map<String, List<Channel>> _searchCache = {};
  final Map<String, String> _groupNames = {};
  final _manualCache = <String, List<ChannelSearchResult>>{};
  final _relatedCache = <String, (List<int>, DateTime)>{};
  String? _preparedFor;
  int? _catalogueFingerprint;

  /// Day passes started, so a test can tell a refresh that ran silently from
  /// one that never ran at all.
  @visibleForTesting
  int dayPasses = 0;
  SportsMatchDiskCache? _diskCache;
  Object? _discoveryKey;
  DateTime? _discoveryUntil;
  List<SportsGame> _discovered = const [];
  Map<(String, int), (String, String, String, String?)> _guideClassifications =
      {};
  Future<List<SportsGame>> discoverGuideEvents(
      {void Function(SportsWorkProgress)? onStatus,
      void Function(SportsGuideDiscovery)? onProgress}) async {
    await _prepareQueue;
    return _discoverGuideEvents(this, onProgress: onProgress);
  }

  List<ChannelMatch> _guideMatches(SportsGame game, SportsMatchPicks picks) =>
      _exactGuideMatches(this, game, picks)
          .where((m) => !_rejectedMatch(picks, game, m))
          .toList();

  bool _rejectedMatch(
          SportsMatchPicks picks, SportsGame game, ChannelMatch m) =>
      picks is SportsMatchRejections &&
      sportsChannelRejected(
          (picks as SportsMatchRejections).rejectedKeysFor(game),
          m.channel.id,
          m.programme ?? _epg.getCurrentProgram(m.channel.epgId));
  Future<void> _prepareQueue = Future.value();
  final Map<String, (Map<String, List<ChannelMatch>>, DateTime, DateTime)>
      _matchCache = {};
  final Map<String, List<ChannelMatch>> _eventMatchCache = {};
  final _eventMatchAge = <String, DateTime>{};
  final _eventMatchUntil = <String, DateTime>{};
  final _eventGuideEvidence = <String, GuideReadEvidence>{};

  void _guideSnapshotChanged(Uint32List? changes,
      {required bool reset, required bool synopsisChanged}) {
    _matchCache.clear();
    final affected = <GuideReadEvidence, bool>{};
    var removed = 0;
    _eventMatchCache.removeWhere((key, _) {
      final evidence = _eventGuideEvidence[key];
      final remove = reset ||
          evidence == null ||
          affected.putIfAbsent(
              evidence,
              () => evidence.affectedBy(changes,
                  synopsisChanged: synopsisChanged));
      if (remove) {
        _eventGuideEvidence.remove(key);
        _eventMatchAge.remove(key);
        _eventMatchUntil.remove(key);
        removed++;
      }
      return remove;
    });
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint('IPTV_SPORTS evidence retained=${_eventMatchCache.length} '
          'invalidated=$removed reset=$reset synopsis=$synopsisChanged');
    }
  }

  List<String> _tennisGuideIds = const [];
  final _tennisGuideCache = <String, Future<List<EpgProgram>>>{};
  final _tennisGuideCoverage = <String, List<EpgProgram>>{};
  Object? _synopsisSnapshotKey;
  DateTime? _synopsisSnapshotUntil;
  Future<List<EpgProgram>>? _synopsisSnapshot;

  Future<List<EpgProgram>> _synopsisProgrammes(DateTime now) {
    final key = (_preparedFor, _epg.changeRevision, _epg.lastUpdated);
    if (_synopsisSnapshotKey == key &&
        _synopsisSnapshotUntil?.isAfter(now) == true &&
        _synopsisSnapshot != null) {
      return _synopsisSnapshot!;
    }
    _synopsisSnapshotKey = key;
    _synopsisSnapshotUntil = now.add(const Duration(minutes: 5));
    return _synopsisSnapshot = () async {
      final rows = <EpgProgram>[];
      final slice = Stopwatch()..start();
      for (final id in _byEpgId.keys) {
        for (final p in [_epg.getCurrentProgram(id), _epg.getNextProgram(id)]) {
          if (p == null) continue;
          for (final boundary in [p.start, p.stop]) {
            if (boundary.isAfter(now) &&
                boundary.isBefore(_synopsisSnapshotUntil!)) {
              _synopsisSnapshotUntil = boundary;
            }
          }
          if (p.description?.isNotEmpty != true) continue;
          final title = _fixtureText(p.title);
          if (_guideIdentity(p, title) != title) rows.add(p);
        }
        if (slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      return rows;
    }();
  }

  String? guideStatusFor(SportsGame game) {
    if (game.league.kind != SportsKind.tennis || _tennisGuideIds.isEmpty) {
      return null;
    }
    final at = _guideReference(game, _clock());
    if (_tennisGuideCoverage.values.any((rows) =>
        rows.any((p) => !p.start.isAfter(at) && p.stop.isAfter(at)))) {
      return null;
    }
    return 'Tennis guide unavailable for this time';
  }

  // Reuse pure text analysis across quality copies and coalesced batches.
  // No channel, timing or confidence decisions live here. The worker's idle
  // and memory-pressure lifecycle releases it with the other matching caches.
  final _programmeIndexes = BoundedIndexCache<_PreparedProgrammes>(
      costOf: (index) => index.rows.length, maxCost: 160000);
  final _programmeTexts =
      _SportsTextCache<(String, String, bool), _ProgrammeTextFacts>(
          budget: 4 * 1024 * 1024);
  DateTime _gameBoundary(SportsGame game, DateTime now) {
    var until = now.add(const Duration(minutes: 5));
    void boundary(DateTime? date) {
      if (date != null && date.isAfter(now) && date.isBefore(until)) {
        until = date;
      }
    }

    boundary(game.end);
    for (final p in game.guideProgrammes) {
      boundary(p.start);
      boundary(p.stop);
    }
    if (isFormulaOne(game)) {
      boundary(game.start.subtract(f1BuildUpLead(game)));
      boundary(game.start);
      boundary(
          game.end ?? game.start.add(f1SessionDuration(game.event?.session)));
    }
    for (final b in game.onlineBroadcasts) {
      boundary(b.expiresAt);
      boundary(b.programme?.start);
      boundary(b.programme?.stop);
    }
    return until;
  }

  Channel? channelById(String id) {
    final i = _byId[id];
    return i == null ? null : _channels[i];
  }

  // A listed broadcaster resolves through the same canonical bucket as the
  // playlist, so every spelling in [_serviceSpellings] finds its channel.
  // Regional selection stays in _networkListingFits, which is where a wrong
  // regional copy is vetoed.
  Iterable<int> _listedNetworkChannels(String name) =>
      _byCanonical[_networkKey(name)] ?? const <int>[];

  /// A provider that spells one service differently ("F-Sports 1", "ESPN 2")
  /// and files it under a category with no region label must still resolve the
  /// scoreboard's listing. The strict country check exists to choose between
  /// regional copies, not to reject the only copy of an unambiguous service.
  bool _networkListingFits(int i, String listed, String country) {
    final name = _names[i];
    final group = _channelHints(i).group;
    // An unscoped listing still belongs to its home market: "FS1" must not add
    // an Australian Fox Sports 1. Other services have no such default.
    final expected = country.isNotEmpty ? country : _serviceCountry(listed);
    if (expected.isEmpty) return true;
    if (_listingCountryFits(expected, name, group)) return true;
    // A copy labelled with another country is never the same service.
    if (_regionTagged(name, group)) return false;
    // The playlist's own spelling of the listing stands as it is; an unlabelled
    // copy under another spelling only stands when no copy carries the region.
    if (_networkBase(name) == _networkBase(listed)) return true;
    for (final j in _byCanonical[_networkKey(listed)] ?? const <int>[]) {
      if (j != i &&
          _listingCountryFits(expected, _names[j], _channelHints(j).group)) {
        return false;
      }
    }
    return true;
  }

  List<Channel> get channels => _channels;
  Iterable<Channel> get skyTennisChannels sync* {
    for (final name in const ['Sky Sports Tennis', 'Sky Sports Main Event']) {
      for (final i in _byCanonical[_networkKey(name)] ?? const <int>[]) {
        if (!_excluded.contains(i)) yield _channels[i];
      }
    }
  }

  /// Only verified UK linear services. Plus feeds and ambiguous regions are
  /// never mapped by a number or a broad substring.
  static String? skyTennisServiceFor(Channel c) {
    if (!_listingCountryFits(
        'United Kingdom', sportsNormalize(c.name), sportsNormalize(c.group))) {
      return null;
    }
    final key = _networkKey(c.name);
    if (key == _networkKey('Sky Sports Tennis')) return '1705';
    if (key == _networkKey('Sky Sports Main Event')) return '1701';
    return null;
  }

  /// Prepare reusable guide state before event feeds arrive. The direct matcher
  /// already reads the local cache; the background implementation snapshots it.
  /// This never performs speculative title queries or changes match results.
  Future<void> primeGuide({void Function(SportsWorkProgress)? onStatus}) =>
      _prepareQueue;

  /// Indexes [channels] (tens of thousands on big providers). Yields to the
  /// event loop in short time slices so a weak box keeps drawing.
  ///
  /// [discover] asks for guide event discovery whether or not anyone is
  /// listening: the startup warm-up wants that work done before the hub opens,
  /// and "nobody to report to" must not read as "no work wanted". A progress
  /// sink still implies discovery, so existing callers are unchanged.
  Future<void> prepare(List<Channel> channels,
          {void Function(SportsWorkProgress)? onStatus,
          void Function(SportsGuideDiscovery)? onGuideProgress,
          bool discover = false}) =>
      _prepareQueue = _prepareQueue.then((_) async {
        await _prepare(channels, onStatus);
        if (discover || onGuideProgress != null) {
          await _discoverGuideEvents(this,
              onProgress: onGuideProgress ?? ((_) {}));
        }
      });

  Future<void> _prepare(List<Channel> channels,
      void Function(SportsWorkProgress)? onStatus) async {
    final progress = SportsProgressReporter(onStatus);
    progress.report(SportsWorkStage.channelIndex, total: channels.length);
    // Check every entry: replacing a middle channel with the same list
    // length used to leave an obsolete index. Yield by elapsed work, not by
    // thousands of rows (which can block a slow TV for many frames).
    final slice = Stopwatch()..start();
    var hash = channels.length;
    for (var i = 0; i < channels.length; i++) {
      final c = channels[i];
      // Content, not object identity: a background warmup must be reusable
      // once the UI passes freshly loaded equivalents. Every field that can
      // change matching, display or playback is in the hash.
      hash = Object.hash(hash, c.id, c.epgId, c.name, c.group, c.url);
      if (i % 256 == 0 && slice.elapsedMilliseconds >= _workSliceMs) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
    }
    final signature = '$hash|${channels.length}';
    if (_preparedFor == signature) return;
    final textCache = _channelTextCache;
    await textCache?.load();
    textCache?.retainNames({for (final channel in channels) channel.name});
    var reusedNames = 0;
    // Rolling hash over the same catalogue fields a JSON encode plus SHA-256
    // used to cover per channel. Tens of thousands of encodes cost seconds
    // on a TV box on every cold index; only in-memory comparison needs it.
    final catalogueHash = StableHash(channels.length);
    final tokenIndex = <String, List<int>>{};
    final byCanonical = <String, List<int>>{};
    final byEpgId = <String, List<int>>{};
    final byId = <String, int>{};
    final excluded = <int>{};
    final names = List<String>.filled(channels.length, '');
    final originalNames = List<String>.filled(channels.length, '');
    var hasOriginalNames = false;
    for (var i = 0; i < channels.length; i++) {
      if (i % 32 == 0 && slice.elapsedMilliseconds >= _workSliceMs) {
        progress.report(SportsWorkStage.channelIndex,
            completed: i, total: channels.length);
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
      final c = channels[i];
      catalogueHash
        ..add(c.id)
        ..add(c.rawId)
        ..add(c.name)
        ..add(c.originalName)
        ..add(c.group)
        ..add(c.epgId);
      final storedText = textCache?[c.name];
      if (storedText != null) reusedNames++;
      final norm = storedText?.$1 ?? _fixtureText(c.name);
      names[i] = norm;
      byId[c.id] = i;
      if (c.name.trimLeft().startsWith('###') || !Channel.isLiveId(c.rawId)) {
        excluded.add(i);
        continue;
      }
      for (final t in norm.trim().split(' ')) {
        if (t.length < 2) continue;
        final list = tokenIndex[t] ??= <int>[];
        if (list.isEmpty || list.last != i) list.add(i);
      }
      final canon = storedText?.$2 ?? _networkKey(c.name);
      textCache?.remember(c.name, norm, canon);
      if (canon.isNotEmpty) (byCanonical[canon] ??= <int>[]).add(i);
      (byEpgId[normalizeEpgId(c.epgId)] ??= <int>[]).add(i);
      // The provider's own name stays searchable under a rename, with the
      // same channel. Display, scoring and search keep the renamed name.
      final original = c.originalName;
      if (original != null) {
        final onorm = _fixtureText(original);
        if (onorm.isNotEmpty && onorm != norm) {
          originalNames[i] = onorm;
          hasOriginalNames = true;
          for (final t in onorm.trim().split(' ')) {
            if (t.length < 2) continue;
            final list = tokenIndex[t] ??= <int>[];
            if (list.isEmpty || list.last != i) list.add(i);
          }
          final ocanon = _networkKey(original);
          if (ocanon.isNotEmpty && ocanon != canon) {
            (byCanonical[ocanon] ??= <int>[]).add(i);
          }
        }
      }
    }
    _catalogueFingerprint = catalogueHash.value;
    // Publish a complete index atomically; concurrent callers await it.
    _channels = channels;
    _names = names;
    _originalNames = originalNames;
    _hasOriginalNames = hasOriginalNames;
    _channelNameFlags = Uint8List(names.length);
    _tokenIndex = tokenIndex;
    _byCanonical = byCanonical;
    _byEpgId = byEpgId;
    _byId = byId;
    _excluded = excluded;
    _hints.clear();
    _searchCache.clear();
    _manualCache.clear();
    _relatedCache.clear();
    _groupNames.clear();
    _guideClassifications.clear();
    _preparedFor = signature;
    // Title reads are scoped to this catalogue in the background worker.
    // A newly enabled playlist can add guide IDs to an otherwise identical
    // time/keyword query, so its old result is no longer complete.
    _guideCache.clear();
    _programmeIndexes.clear();
    _matchCache.clear();
    _eventMatchCache.clear();
    _eventMatchAge.clear();
    _eventMatchUntil.clear();
    _eventGuideEvidence.clear();
    if (_epg is _WorkerGuide) {
      _epg.reads.configure(_byEpgId.keys);
    }
    _tennisGuideCache.clear();
    _tennisGuideCoverage.clear();
    _tennisGuideIds = {
      for (final i in _channelsNaming([' tennis ', ' atp ', ' wta ']))
        if (!_excluded.contains(i) && _channels[i].epgId.isNotEmpty)
          normalizeEpgId(_channels[i].epgId)
    }.take(512).toList();
    _scopeTitleFetch(channels);
    if (textCache != null) unawaited(textCache.flush());
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint('IPTV_SPORTS channel_text reused=$reusedNames '
          'total=${channels.length}');
    }
  }

  /// Every stored form of each catalogue guide id (raw, trimmed,
  /// lowercased). Title searches run scoped to catalogue channels, but the
  /// programme table keeps the provider's own casing while matching itself
  /// is case-insensitive — handing the worker guide every form means a
  /// mixed-case row is never silently out of scope. The scorer still
  /// verifies each returned row, so extra forms can only widen recall.
  static List<String> scopeGuideIds(Iterable<String> epgIds) {
    final out = <String>{};
    for (final id in epgIds) {
      if (id.isEmpty) continue;
      out.add(id);
      final trimmed = id.trim();
      if (trimmed.isNotEmpty && trimmed != id) out.add(trimmed);
      final lower = trimmed.toLowerCase();
      if (lower.isNotEmpty && !out.contains(lower)) out.add(lower);
    }
    return out.toList(growable: false);
  }

  /// Channels the matcher indexes: the preferred playlist first, then
  /// everything else, so a game missing from the preferred playlist still
  /// finds a channel. Every caller must use this order — the index
  /// signature folds channels in order, so a different order rebuilds the
  /// whole index even when the channels are identical.
  ///
  /// Reads `sportsMatchChannels`, not `visibleLiveChannels`: a playlist kept
  /// for Sports matching only is not browsable in Live TV but still supplies
  /// channels here.
  ///
  /// A playlist with Sports search turned off is still indexed here. The hub's
  /// picker searches by hand across every playlist, so only automatic
  /// suggestions are narrowed - see [prepare]'s `automaticOffPlaylists`.
  /// Stable fingerprint for a disk-cached Sports board. Unlike `Object.hash`,
  /// it is the same after a restart. It covers the enabled playlist setup and
  /// the channel count, not each channel's fields: the live probe can correct
  /// one stream id shortly after startup, which used to make every save miss
  /// the next cold restore. Restore separately resolves every matched channel
  /// id against the current catalogue, so a removed channel still clears the
  /// board, and the background pass rechecks renamed or replaced channels.
  static int catalogueFingerprint(
      PlaylistManager playlist, List<Channel> channels) {
    final profiles = [...playlist.profiles]
      ..sort((a, b) => a.id.compareTo(b.id));
    final hash = StableHash(channels.length);
    for (final profile in profiles) {
      hash
        ..add(profile.id)
        ..add(profile.enabled)
        ..add(profile.sportsOnly)
        ..add(profile.includeLive)
        ..add(profile.includeSports)
        ..add(profile.categoryLayout);
    }
    return hash.value;
  }

  static List<Channel> matchChannels(PlaylistManager playlist,
      {String? preferredId}) {
    final all = playlist.sportsMatchChannels;
    if (preferredId == null) return all;
    final preferred = playlist.sportsMatchChannelsFor(preferredId);
    if (preferred.isEmpty) return all;
    final seen = {for (final c in preferred) c.id};
    return [
      ...preferred,
      for (final c in all)
        if (!seen.contains(c.id)) c,
    ];
  }

  /// Hands the worker guide its catalogue scope after an index rebuild.
  /// A plain fake or direct guide (tests, non-worker use) ignores this.
  void _scopeTitleFetch(List<Channel> channels) {
    final guide = _epg;
    if (guide is _WorkerGuide) {
      guide.titleChannelScope =
          scopeGuideIds([for (final c in channels) c.epgId]);
    }
  }

  /// Clubs that providers shorten differently from ESPN, one line per club.
  /// Every code on a line stands for the same club: a guide's "ARZ @ SEA"
  /// and ESPN's "ARI @ SEA" are one fixture.
  static const _shortCodeGroups = <List<String>>[
    ['ari', 'arz'], // Arizona Cardinals
    ['was', 'wsh'], // Washington Commanders
    ['jax', 'jac'], // Jacksonville Jaguars
    ['sf', 'sfo'], // San Francisco 49ers
    ['tb', 'tam'], // Tampa Bay Buccaneers
    ['ne', 'nep'], // New England Patriots
    ['gb', 'gbp'], // Green Bay Packers
    ['no', 'nos'], // New Orleans Saints
    ['kc', 'kan'], // Kansas City Chiefs
    ['lv', 'lvr'], // Las Vegas Raiders
  ];

  static final Map<String, List<String>> _shortCodeAliases = {
    for (final group in _shortCodeGroups)
      for (final code in group)
        code: [
          for (final other in group)
            if (other != code) other
        ],
  };

  /// [_teamPhrases] for callers outside matching — the team-mapping proposal
  /// engine in `team_channel_proposals.dart` compares a channel's name against
  /// these rather than re-deriving what a club may be called.
  static List<String> teamPhrases(SportsTeam t,
          {bool college = false,
          bool soccer = false,
          bool shortCodes = false}) =>
      _teamPhrases(t,
          college: college, soccer: soccer, shortCodes: shortCodes);

  /// Name phrases a channel or program title may use for [t] — nickname
  /// and full name. City names alone are skipped (two New York teams).
  /// [shortCodes] admits two-letter abbreviations. An event label that pairs
  /// both teams ("B01: 7pm KC @ BUF") identifies the matchup as surely with a
  /// short code as a long one; guide titles keep the longer minimum so a stray
  /// word such as "No" cannot stand in for a team.
  static List<String> _teamPhrases(SportsTeam t,
      {bool college = false, bool soccer = false, bool shortCodes = false}) {

    final codeMin = shortCodes ? 2 : 3;
    final out = <String>{};
    for (final s in [
      t.shortName,
      t.name,
      if (college) t.location ?? '',
      if (t.abbreviation.trim().length >= codeMin) t.abbreviation,
    ]) {
      final n = sportsClubIdentity(sportsNormalize(s));
      if (n.trim().length >=
          (s == t.abbreviation ? codeMin : (college ? 3 : 4))) {
        out.add(n);
      }
    }
    if (!college && !soccer) {
      // Providers shorten some clubs differently from ESPN, so a guide row
      // reads "ARZ @ SEA" where the scoreboard says "ARI @ SEA". Either code
      // names the same club; without this the matchup misses by one letter.
      final code = sportsNormalize(t.abbreviation).trim();
      for (final alias in _shortCodeAliases[code] ?? const <String>[]) {
        if (alias.length >= codeMin) {
          out.add(sportsClubIdentity(sportsNormalize(alias)));
        }
      }
    }
    if (soccer) {
      for (final name in out.toList()) {
        out.addAll(sportsSoccerClubAliases(name));
        final country = _koreanNationalTeam.firstMatch(name);
        if (country != null) {
          final aliases = const {'north korea', 'korea dpr', 'dpr korea'}
                  .contains(country[1])
              ? const ['north korea', 'korea dpr', 'dpr korea']
              : const ['south korea', 'korea republic', 'republic of korea'];
          for (final alias in aliases) {
            out.add(' $alias${country[2] ?? ''} ');
          }
        }
        final words = name.trim().split(' ');
        if (const {'fc', 'afc', 'sc'}.contains(words.first)) words.removeAt(0);
        if (words.isNotEmpty &&
            const {'fc', 'afc', 'sc'}.contains(words.last)) {
          words.removeLast();
        }
        // Retain a multiword club identity; a guide commonly omits a trailing
        // FC/SC, and a provider's own label keeps the full name.
        if (words.length >= 2 && words.join(' ').length >= 6) {
          out.add(' ${words.join(' ')} ');
        }

      }
    }
    if (!college) {
      final countryName = soccer
          ? t.name.toLowerCase().trim().replaceFirst(_countryYouthSuffix, '')
          : t.name.toLowerCase().trim();
      for (final alias
          in sportsCountryTeamAliases[countryName] ?? const <String>[]) {
        out.add(sportsNormalize(alias));
      }
    }
    if (shortCodes) {
      // Providers squeeze each side of a matchup into its first three letters
      // ("GRA @ 7 TEX" for Grambling at Texas), which is shorter than any
      // abbreviation ESPN publishes for a school. A code that opens the name
      // or abbreviation still names that side. These phrases are only built
      // for fixture labels, where both sides must appear together.
      for (final s in [t.abbreviation, t.shortName, t.location ?? '']) {
        final n = sportsNormalize(s).trim();
        if (n.length > 3 && !n.contains(' ')) {
          out.add(' ${n.substring(0, 3)} ');
        }
      }
    }
    if (college) {
      // Exact normalized identities only. Lookup cost stays proportional to
      // this team's phrases as the verified school vocabulary grows.
      for (final name in out.toList()) {
        final aliases = _schoolAliases[name];
        if (aliases != null) out.addAll(aliases);
      }
      for (final n in out.toList()) {
        // Keep the full form too: retrieval must find either spelling.
        final short = n
            .replaceAll(' saint ', ' st ')
            .replaceAll(' state ', ' st ')
            .replaceAll(' university ', ' univ ');
        out.add(short);
        out.add(n.replaceAll(' s ', 's '));
        out.add(short.replaceAll(' s ', 's '));
        if (n.startsWith(' st ')) {
          final saint = n.replaceFirst(' st ', ' saint ');
          out.add(saint);
          out.add(saint.replaceAll(' s ', 's '));
        }
      }
    }
    return out.toList();
  }

  /// The place a provider names a club by instead of its full name
  /// ("New England" for New England Revolution), spaced for the name index, or
  /// null when the club name carries no separate place to shorten to.
  ///
  /// A leading brand word is dropped and what remains is the place ("Sporting
  /// Kansas City" → "kansas city", "FC Dallas" → "dallas"); otherwise the
  /// club's last word is its nickname ("New England Revolution" → "new
  /// england", "Philadelphia Union" → "philadelphia", "St. Louis City SC" →
  /// "st louis").
  @visibleForTesting
  static String? placePhrase(SportsTeam team) {
    final name = sportsClubIdentity(sportsNormalize(team.name)).trim();
    if (name.isEmpty) return null;
    final words = name.split(' ').where((w) => w.isNotEmpty).toList();
    var branded = false;
    while (words.length > 1 && _clubMarkers.contains(words.first)) {
      words.removeAt(0);
      branded = true;
    }
    while (words.length > 1 && _clubMarkers.contains(words.last)) {
      words.removeLast();
    }
    final area = (branded || words.length == 1
            ? words
            : words.sublist(0, words.length - 1))
        .join(' ');
    if (area.length < 6 || area == name) return null;
    return ' $area ';
  }

  /// Both sides' places, in the same shape as [_nameGroups]. Null unless both
  /// sides have one and they are different, so a same-place derby can never
  /// pair its two clubs by place alone.
  static List<List<String>>? _placeGroups(SportsGame g) {
    if (g.league.kind != SportsKind.team) return null;
    final first = placePhrase(g.home), second = placePhrase(g.away);
    if (first == null || second == null || first == second) return null;
    return [
      [first],
      [second]
    ];
  }

  /// The name groups a channel name or guide title must all contain (one
  /// phrase from each). Team sports: the two teams. Fights: the two
  /// fighters (tennis: players), by full or last name — event channels say
  /// "Allen vs Duncan".
  /// Golf/racing: the event alone ("singapore grand prix").
  static List<List<String>> _nameGroups(SportsGame g,
      {bool shortCodes = false}) {
    switch (g.league.kind) {
      case SportsKind.team:
        final college = _isCollege(g.league);
        final first = _teamPhrases(g.home,
            college: college, soccer: g.league.soccer, shortCodes: shortCodes);
        final second = _teamPhrases(g.away,
            college: college, soccer: g.league.soccer, shortCodes: shortCodes);
        final shared = first.toSet().intersection(second.toSet());
        return [
          first.where((p) => !shared.contains(p)).toList(),
          second.where((p) => !shared.contains(p)).toList(),
        ];
      case SportsKind.fight:
      case SportsKind.tennis:
        final first = _fighterPhrases(g.home);
        final second = _fighterPhrases(g.away);
        final shared = first.toSet().intersection(second.toSet());
        // One mention of "Williams" cannot prove both Williams sisters.
        return [
          first.where((p) => !shared.contains(p)).toList(),
          second.where((p) => !shared.contains(p)).toList(),
        ];
      case SportsKind.broadcast:
      case SportsKind.golf:
      case SportsKind.racing:
        if (g.isScheduleOnly && g.league.kind == SportsKind.racing) {
          return [
            (g.event?.matchingNames ?? const <String>[])
                .map(sportsNormalize)
                .where((n) => n.trim().length >= 5)
                .toList(),
            g.league.seriesPhrases.map(sportsNormalize).toList(),
          ];
        }
        final title = sportsNormalize(g.event?.title ?? g.home.name);
        if (g.league.kind == SportsKind.racing &&
            [g.league.name, g.league.shortName, ...g.league.seriesPhrases]
                .any((name) => sportsNormalize(name) == title)) {
          return [];
        }
        final out = <String>{if (title.trim().length >= 6) title};
        // Sponsors pad the names ("Singapore Airlines Singapore Grand
        // Prix", "Butterfield Bermuda Championship"); guides use the core.
        final words = title.trim().split(' ');
        final gp = title.indexOf(' grand prix ');
        if (gp > 0) {
          final before = title.substring(0, gp).trim().split(' ').last;
          out.add(' $before grand prix ');
        } else if (g.league.kind == SportsKind.golf && words.length > 2) {
          final core = words.sublist(words.length - 2);
          if (core.any((word) => !_MatchTerms._generic.contains(word))) {
            out.add(' ${core.join(' ')} ');
          }
        }
        return [out.toList()];
    }
  }

  static const _nameSuffixes = {'jr', 'sr', 'ii', 'iii', 'iv'};

  static List<String> _fighterPhrases(SportsTeam t) {
    final full = _playerText(t.name);
    final words =
        full.trim().split(' ').where((w) => !_nameSuffixes.contains(w));
    final last = words.isEmpty ? null : words.last;
    final parts = words.toList();
    return {
      if (full.trim().length >= 4) full,
      // Providers often write "Bu, Yunchaokete" or "Struff, Jan-Lennard".
      if (parts.length > 1)
        ' ${parts.last} ${parts.take(parts.length - 1).join(' ')} ',
      if (last != null && last.length >= 2) ' $last ',
      if (parts.length > 1 && last!.length >= 2) ...[
        ' ${parts.first[0]} $last ',
        ' $last ${parts.first[0]} ',
      ],
      if (_playerText(t.shortName).trim().length >= 4) _playerText(t.shortName),
    }.toList();
  }

  static DateTime _guideReference(SportsGame game, DateTime now) {
    if (isF1BuildUp(game, now)) return now;
    if (game.league.kind == SportsKind.tennis &&
        game.state == GameState.live &&
        now.difference(game.start).abs() < const Duration(hours: 12)) {
      return now;
    }
    if (game.state == GameState.live &&
        now.isAfter(game.start) &&
        now.isBefore(game.end ?? game.start.add(const Duration(hours: 12)))) {
      return now;
    }
    return game.start;
  }

  /// When a guide programme for [g] may start: around a game's start; a
  /// fight card's main event comes hours after the prelims; a golf round
  /// runs all day, so its day (today's, while it's on).
  (DateTime, DateTime) _guideWindow(SportsGame g) {
    if (g.league.kind == SportsKind.racing && g.end != null) {
      return (g.start.subtract(const Duration(hours: 2)), g.end!);
    }
    if (g.end != null) {
      final time = _clock().toUtc();
      final now = DateTime.utc(time.year, time.month, time.day, time.hour);
      final from = now.isAfter(g.start) &&
              now.isBefore(g.end!.add(const Duration(days: 1)))
          ? now.subtract(const Duration(hours: 2))
          : g.start;
      return (from, from.add(const Duration(hours: 24)));
    }
    // Tennis times are "not before": a match often starts hours late.
    final after = switch (g.league.kind) {
      SportsKind.fight => const Duration(hours: 5),
      SportsKind.tennis => const Duration(hours: 4),
      _ => const Duration(minutes: 30),
    };
    final reference = _guideReference(g, _clock().toUtc());
    final latest = g.start.add(after);
    final liveLatest = reference.add(const Duration(minutes: 30));
    return (
      g.start.subtract(const Duration(minutes: 60)),
      liveLatest.isAfter(latest) ? liveLatest : latest
    );
  }

  /// Channel indexes whose name contains one of [phrases] as whole words.
  /// Renamed channels are also reachable by the provider name underneath.
  Set<int> _channelsNaming(List<String> phrases) {
    final hits = _naming(phrases, _names, _tokenIndex);
    if (_hasOriginalNames) {
      hits.addAll(_naming(phrases, _originalNames, _tokenIndex));
    }
    return hits;
  }

  /// A date written in an event channel's name ("Oct 13", "13 Oct",
  /// "2026-10-13"), or null. Lets yesterday's leftover event channels — and the
  /// next meeting of the same two teams — be told apart from today's.
  static ({int? year, int month, int day, bool ambiguous})? _dateInName(
      String norm) {
    final m1 = RegExp(
            r' (jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]* (\d{1,2}) ')
        .firstMatch(norm);
    if (m1 != null) {
      return (
        year: null,
        month: _months[m1.group(1)]!,
        day: int.parse(m1.group(2)!),
        ambiguous: false
      );
    }
    final m2 = RegExp(
            r' (\d{1,2}) (jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]* ')
        .firstMatch(norm);
    if (m2 != null) {
      return (
        year: null,
        month: _months[m2.group(2)]!,
        day: int.parse(m2.group(1)!),
        ambiguous: false
      );
    }
    // ISO "2026-10-13" (normalized to " 2026 10 13 ").
    final m3 = RegExp(r' (20\d\d) (\d{1,2}) (\d{1,2}) ').firstMatch(norm);
    if (m3 != null) {
      final month = int.parse(m3.group(2)!);
      final day = int.parse(m3.group(3)!);
      if (month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return (
          year: int.parse(m3.group(1)!),
          month: month,
          day: day,
          ambiguous: false
        );
      }
    }
    final numeric = RegExp(r' (\d{1,2}) (\d{1,2}) (20\d\d) ').firstMatch(norm);
    if (numeric != null) {
      final first = int.parse(numeric[1]!);
      final second = int.parse(numeric[2]!);
      if (first >= 1 &&
          first <= 31 &&
          second >= 1 &&
          second <= 31 &&
          (first <= 12 || second <= 12)) {
        return (
          year: int.parse(numeric[3]!),
          month: second <= 12 ? second : first,
          day: second <= 12 ? first : second,
          ambiguous: first <= 12 && second <= 12
        );
      }
    }
    return null;
  }

  static final _dateMatcher = SportsDateMatcher();
  static bool _dateFits(SportsListingDate date, DateTime reference) =>
      _dateMatcher.matches(date, reference);

  bool _dateFitsEvent(({int? year, int month, int day, bool ambiguous}) date,
          SportsGame game) =>
      _dateFits(
          date,
          game.end == null
              ? game.start
              : _guideReference(game, _clock().toUtc()));

  /// Providers carry the same game in many languages; the app's audience
  /// watches North American / English feeds, so those rank first and
  /// obviously foreign ones (country tags in the name) sink. Only reorders —
  /// nothing is dropped except for network matches.
  int _regionBias(int index) {
    final tokens = _names[index].trim().split(' ');
    var bias = 0;
    for (final t in tokens) {
      if (_englishTags.contains(t)) bias = math.max(bias, 10);
      if (_foreignTags.contains(t)) return -30;
    }
    return bias;
  }

  _ChannelHints _channelHints(int i) => _hints.putIfAbsent(i, () {
        final c = _channels[i];
        // The guide-only worker needs hints only for channels with exact
        // programme bindings, not a fuzzy text index for its whole catalogue.
        final name =
            _names[i].isEmpty ? (_names[i] = _fixtureText(c.name)) : _names[i];
        final date = _dateInName(name);
        final persistent = date == null &&
            !_fixtureSeparator.hasMatch(name) &&
            !_placeholder.hasMatch(name) &&
            !_idleWords.hasMatch(name) &&
            !RegExp(r' (?:ppv|day|court|round|next|end|live) ')
                .hasMatch(name) &&
            name.trim().split(' ').length <= 9;
        return _ChannelHints(
            _groupNames.putIfAbsent(c.group, () => _fixtureText(c.group)),
            date,
            _regionBias(i),
            persistent,
            _networkKey(c.name));
      });

  int _nameFlags(int i) {
    final cached = _channelNameFlags[i];
    if (cached != 0) return cached;
    final name = _names[i];
    return _channelNameFlags[i] = _nameChecked |
        (_idleWords.hasMatch(name) ? _nameIdle : 0) |
        (_replayWords.hasMatch(name) || name.startsWith(' end ')
            ? _nameReplay
            : 0);
  }

  bool _eligible(int i, SportsGame game) {
    if (_excluded.contains(i)) return false;
    final flags = _nameFlags(i);
    if ((flags & _nameIdle) != 0) return false;
    if (game.state != GameState.post && (flags & _nameReplay) != 0) {
      return false;
    }
    final date = _channelHints(i).date;
    return date == null || _dateFitsEvent(date, game);
  }

  /// Only exact, current program evidence may supersede a stale dynamic
  /// slot's display name. Headers/non-live IDs remain excluded; an idle or
  /// recorded current guide never qualifies. Name/coverage matching is unchanged.
  bool _exactGuideEligible(int i, SportsGame game, EpgProgram p) {
    if (_eligible(i, game)) return true;
    if (_excluded.contains(i)) return false;
    final date = _channelHints(i).date;
    if (date == null || _dateFitsEvent(date, game)) return false;
    if (game.league.kind != SportsKind.tennis) {
      // Rotating PPV slot names can be weeks old even in a freshly downloaded
      // playlist. A current guide fixture is stronger evidence than that label.
      // The caller has already checked opponents/event, sport and session.
      final reference = _guideReference(game, _clock());
      final title = _fixtureText(p.title);
      final listedDate = _dateInName(title);
      return !p.start.isAfter(reference) &&
          p.stop.isAfter(reference) &&
          !_nonLiveCoverage(p) &&
          (listedDate == null || _dateFitsEvent(listedDate, game));
    }
    if (game.league.kind != SportsKind.tennis ||
        (_nameFlags(i) & (_nameIdle | _nameReplay)) != 0) {
      return false;
    }
    return tennisProgrammeIsExact(game, p, requireTournament: true);
  }

  /// Shared by the local guide and optional first-party linear schedules.
  /// One player pair, or an explicit tournament + single-court guide slot.
  /// A numbered channel is never treated as a court assignment.
  static bool tennisProgrammeIsExact(SportsGame game, EpgProgram p,
      {bool requireTournament = false}) {
    if (game.league.kind != SportsKind.tennis || _nonLiveCoverage(p)) {
      return false;
    }
    final title = _fixtureText(p.title);
    // SQL uses bounded synopses. A boundary-length value may omit a second
    // fixture; it cannot establish an exact match from introductory copy.
    if (!_otherFixture(title) &&
        ((p.description?.length ?? 0) >= 640 || p.description?.length == 320)) {
      return false;
    }
    final text = _otherFixture(title)
        ? title
        : '$title${_fixtureText(_guideDescription(p))}';
    final terms = _MatchTerms(game);
    if (terms.conflicts(game, text) || _idleWords.hasMatch(text)) {
      return false;
    }
    if (requireTournament && !terms.event.any(text.contains)) return false;
    final date = _dateInName(text);
    if (date != null && !_dateFits(date, game.start)) return false;
    final court = _MatchTerms._court(sportsNormalize(game.event?.court ?? ''));
    if (court != null &&
        court == _MatchTerms._court(text) &&
        terms.event.any(text.contains) &&
        // Tennis Channel's "Center Court" show covers multiple tournaments.
        // Its title is not evidence of a dedicated centre-court feed.
        !_tennisCourtBrand.hasMatch(title) &&
        !text.contains(' around the world ') &&
        !_otherFixture(text) &&
        !_tennisPair.hasMatch(text) &&
        !RegExp(r' court (?:no )?\d+ (?:and|to|or|\d)').hasMatch(text) &&
        !_multiTennis.hasMatch(text)) {
      return true;
    }
    if (!_opponentsFit(game, _nameGroups(game), text)) return false;
    // Require a single relational phrase. An introductory matchup in a title
    // can be trusted independently of incidental historical synopsis copy.
    final groups = _nameGroups(game);
    var pairs = _tennisPair.allMatches(text).toList();
    // A dash after "A vs B" usually introduces the tournament/date. Only
    // interpret dashes as pair separators when no explicit relation exists.
    if (pairs.isEmpty) {
      pairs = _tennisDashPair.allMatches(text).where((m) {
        final before = '${text.substring(0, m.start)} ';
        final after = ' ${text.substring(m.end)}';
        return (groups[0].any(before.contains) &&
                groups[1].any(after.contains)) ||
            (groups[1].any(before.contains) && groups[0].any(after.contains));
      }).toList();
    }
    if (pairs.length != 1 || _multiTennis.hasMatch(text)) return false;
    final separator = pairs.single;
    final before = '${text.substring(0, separator.start)} ';
    final after = ' ${text.substring(separator.end)}';
    // A different explicit initial must not fall back to the shared surname.
    for (final player in [game.home, game.away]) {
      final words = _playerText(player.name).trim().split(' ');
      if (words.length < 2) continue;
      final initials = RegExp(' ([a-z]) ${RegExp.escape(words.last)} ')
          .allMatches(text)
          .map((m) => m[1]);
      if (initials.isNotEmpty &&
          !initials.contains(words.first[0]) &&
          !text.contains(_playerText(player.name))) {
        return false;
      }
    }
    return (groups[0].any(before.contains) && groups[1].any(after.contains)) ||
        (groups[1].any(before.contains) && groups[0].any(after.contains));
  }

  /// Manual search chips use the same event metadata as automatic matching.
  static bool tennisListingFits(
      SportsGame game, String title, String tournament) {
    if (game.league.kind != SportsKind.tennis) return false;
    final terms = _MatchTerms(game);
    final text = sportsNormalize(title);
    if (_replayWords.hasMatch(text) || terms.conflicts(game, text)) {
      return false;
    }
    if (_otherFixture(text)) {
      return _opponentsFit(game, _nameGroups(game), text) &&
          (tournament.isEmpty ||
              terms.event.any(sportsNormalize(tournament).contains));
    }
    return terms.event.any(text.contains);
  }

  static List<String> searchSuggestions(SportsGame game) {
    String player(SportsTeam t) {
      final words = t.name.split(RegExp(r'\s+'));
      return words.last.length >= 3 ? words.last : t.name;
    }

    final terms = _MatchTerms(game);
    final suggestions = <String>[
      if (!game.league.isField) ...[
        game.league.kind == SportsKind.team
            ? game.first.shortName
            : player(game.first),
        game.league.kind == SportsKind.team
            ? game.second.shortName
            : player(game.second),
      ],
      // The broadcaster that carries this game is the most useful search term
      // there is; the league label matches every feed in the league at once.
      ...game.broadcasts.take(4),
      game.league.shortName,
      if (game.event?.title.isNotEmpty == true) game.event!.title,
      ...terms.event
          .where((p) => p.trim().split(' ').length == 1)
          .map((p) => p.trim()),
      ...terms.sport.map((p) => p.trim()),
    ];
    final seen = <String>{};
    return suggestions
        .where((s) => s.trim().isNotEmpty && seen.add(sportsNormalize(s)))
        .toList();
  }

  /// Share the paged guide lookup across concurrent callers and reuse its
  /// results for 15 minutes. The exact scorer still checks each programme's
  /// time window; a score/clock tick does not need another database scan.
  final Map<String, _GuideQuery> _guideCache = {};
  int get _guideQueryRevision =>
      _epg is _WorkerGuide ? _epg.queryRevision : _epg.changeRevision;

  Future<List<EpgProgram>> _guideHits(
      DateTime from, DateTime to, Set<String> terms) {
    // Live reference times advance on every score tick. Query a stable hour
    // envelope, then apply precise programme windows in the scorer below.
    from = DateTime.fromMillisecondsSinceEpoch(
        from.millisecondsSinceEpoch ~/ 3600000 * 3600000,
        isUtc: true);
    to = DateTime.fromMillisecondsSinceEpoch(
        (to.millisecondsSinceEpoch ~/ 3600000 + 1) * 3600000,
        isUtc: true);
    // A guide refresh changes lastUpdated: rescan at once, not after 15 min.
    final generation = (_epg.lastUpdated, _guideQueryRevision);
    final key =
        '${_epg.lastUpdated?.millisecondsSinceEpoch}|$_guideQueryRevision|'
        '${from.millisecondsSinceEpoch}|${to.millisecondsSinceEpoch}|'
        '${(terms.toList()..sort()).join('\u0001')}';
    final now = _clock();
    _guideCache.removeWhere((_, v) =>
        v.generation != generation ||
        now.isBefore(v.fetchedAt) ||
        now.difference(v.fetchedAt) > const Duration(minutes: 15));
    final hit = _guideCache[key];
    if (hit != null) return hit.result;
    _GuideQuery? reusable;
    var missing = terms;
    for (final entry in _guideCache.values) {
      if (entry.from.isAfter(from) || entry.to.isBefore(to)) continue;
      // The title query is a substring search. A previous shorter term covers
      // the longer one too, but never the reverse.
      final uncovered =
          terms.where((term) => !entry.terms.any(term.contains)).toSet();
      if (uncovered.isEmpty) return entry.result;
      if (uncovered.length < missing.length) {
        reusable = entry;
        missing = uncovered;
      }
    }
    final previous = reusable;
    late final Future<List<EpgProgram>> future;
    final fresh = _epg.findProgrammesByTitle(from, to, missing.toList());
    future = (previous == null
            ? fresh
            : Future.wait([
                previous.result,
                fresh,
              ]).then((parts) => <String, EpgProgram>{
                  for (final rows in parts)
                    for (final p in rows)
                      '${p.channelId}|${p.start.millisecondsSinceEpoch}': p,
                }.values.toList()))
        .catchError((Object error, StackTrace stack) {
      if (identical(_guideCache[key]?.result, future)) _guideCache.remove(key);
      Error.throwWithStackTrace(error, stack);
    });
    _guideCache[key] = _GuideQuery(generation, from, to,
        {...?previous?.terms, ...terms}, future, previous?.fetchedAt ?? now);
    while (_guideCache.length > 8) {
      _guideCache.remove(_guideCache.keys.first);
    }
    return future;
  }

  /// Suggestions for every game in [games], keyed by
  /// [SportsChannelPicks.eventKey], best first, at most [limit] each.
  // Retain bounded scoreboard identities across progressive/rematch batches.
  final _knownTennisTerms = <String, DateTime>{};

  /// Seed tournament context from the complete schedule before matching smaller
  /// batches. Context is vocabulary only; it never confirms a channel.
  Future<bool> rememberMatchContext(List<SportsGame> games) async {
    final now = _clock();
    var changed = false;
    for (final game in games) {
      if (game.league.kind != SportsKind.tennis) continue;
      for (final term in _MatchTerms._eventTerms(game)) {
        if (!_knownTennisTerms.containsKey(term)) changed = true;
        _knownTennisTerms[term] = now;
      }
    }
    return changed;
  }

  /// How many event identities have been encoded. A pass that reuses its picks
  /// and its game models must not add to this; a poll that rebuilt either did.
  @visibleForTesting
  static int identityComputations = 0;

  /// Inputs that affect channel evidence. Score/clock updates deliberately do
  /// not invalidate matching; fixture, broadcast and manual-pick changes do.
  static String matchingIdentity(SportsGame g, SportsMatchPicks picks,
      {bool includeBroadcasts = true,
      bool includePick = true,
      bool includeGuideProgrammes = true}) {
    identityComputations++;
    return _matchingIdentity(g, picks,
        includeBroadcasts: includeBroadcasts,
        includePick: includePick,
        includeGuideProgrammes: includeGuideProgrammes);
  }

  static String _matchingIdentity(SportsGame g, SportsMatchPicks picks,
          {bool includeBroadcasts = true,
          bool includePick = true,
          bool includeGuideProgrammes = true}) =>
      jsonEncode([
        g.league.id,
        g.league.allowSportOnlySuggestions,
        g.id,
        g.start.millisecondsSinceEpoch,
        g.end?.millisecondsSinceEpoch,
        g.home.name,
        g.home.shortName,
        g.home.location,
        g.home.abbreviation,
        g.away.name,
        g.away.shortName,
        g.away.location,
        g.away.abbreviation,
        g.event?.title,
        g.event?.venue,
        g.event?.court,
        g.event?.session,
        g.event?.matchingNames,
        g.state.name,
        if (includeGuideProgrammes && g.guideProgrammes.isNotEmpty)
          [
            for (final p in g.guideProgrammes)
              [
                p.channelId,
                p.start.millisecondsSinceEpoch,
                p.stop.millisecondsSinceEpoch,
                p.title,
                p.description,
                p.isLive
              ]
          ],
        if (includeBroadcasts) g.broadcasts,
        if (includeBroadcasts)
          [
            for (final listing in [
              ...g.scoreboardBroadcasts,
              ...g.onlineBroadcasts
            ])
              listing.evidenceKey
          ],
        if (includePick) picks.channelIdFor(g),
        if (includePick && picks is SportsMatchRejections)
          (picks as SportsMatchRejections).rejectedKeysFor(g).toList()..sort(),
      ]);

  /// Finish the watchable window before querying the rest of the day. All
  /// live fixtures stay together so shared-feed confidence is resolved before
  /// publication. The final result still includes every requested fixture.
  Future<Map<String, List<ChannelMatch>>> matchDay(
      List<SportsGame> games, SportsMatchPicks picks,
      {int limit = 8,
      bool includeGuide = true,
      bool includePossible = false,
      // Runs ahead of work already queued in a matcher that owns a work
      // queue. The synchronous matcher has no queue, so it ignores this.
      bool interactive = false,
      void Function(Map<String, List<ChannelMatch>> matches)? onProgress,
      void Function(SportsWorkProgress)? onStatus,
      void Function(List<SportsGame>)? onGuideEvents,
      void Function(SportsGuideDiscovery)? onGuideProgress}) async {
    dayPasses++;
    if (!includeGuide || (onGuideEvents == null && onGuideProgress == null)) {
      return _matchDayProgressive(games, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onProgress: onProgress,
          onStatus: onStatus);
    }
    Future<void>? discovery;
    final previewReady = Completer<void>();
    void finishPreview() {
      if (!previewReady.isCompleted) previewReady.complete();
    }

    void startDiscovery() {
      // Offer early guide coverage in a bounded slice, then resume discovery
      // after the first fixture preview. Both keep the same worker snapshot;
      // a later request cannot replace it while either operation still reads it.
      discovery ??= _discoverGuideEvents(this,
              picks: picks,
              onProgress: onGuideProgress,
              resumeAfterPreview: previewReady.future)
          .then<void>((games) => onGuideEvents?.call(games),
              onError: (Object error, StackTrace stack) {
        // The ordinary discovery path remains retryable. Its optional overlap
        // must not discard successful fixture matches if discovery fails.
        debugPrint('Sports discovery: ${error.runtimeType}');
      });
    }

    try {
      await _prepareQueue;
      startDiscovery();
      final result = await _matchDayProgressive(games, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onStatus: onStatus,
          onProgress: onProgress,
          onGuideWait: finishPreview);
      onProgress?.call(result);
      return result;
    } finally {
      finishPreview();
      await discovery;
    }
  }

  Future<Map<String, List<ChannelMatch>>> _matchDayProgressive(
      List<SportsGame> games, SportsMatchPicks picks,
      {int limit = 8,
      bool includeGuide = true,
      bool includePossible = false,
      void Function(Map<String, List<ChannelMatch>> matches)? onProgress,
      void Function(SportsWorkProgress)? onStatus,
      void Function()? onGuideWait}) async {
    final now = _clock();
    final hot = games.where((g) => isReadyToWatch(g, now)).toList();
    if (!includeGuide ||
        onProgress == null ||
        hot.isEmpty ||
        hot.length == games.length) {
      return _matchDay(games, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onProgress: onProgress,
          onStatus: onStatus,
          onGuideWait: onGuideWait);
    }
    // Learn tournament context from the complete day, not just the first batch.
    for (final g in games.where((g) => g.league.kind == SportsKind.tennis)) {
      for (final term in _MatchTerms._eventTerms(g)) {
        _knownTennisTerms[term] = now;
      }
    }
    void stage(SportsWorkProgress update, int completed) {
      if (onStatus == null) return;
      onStatus(update.stage == SportsWorkStage.matching
          ? SportsWorkProgress(update.stage,
              completed: completed + update.completed,
              total: games.length,
              detail: update.detail,
              failed: update.failed)
          : update);
    }

    final early = await _matchDay(hot, picks,
        limit: limit,
        includePossible: includePossible,
        onProgress: onProgress,
        onStatus: (update) => stage(update, 0),
        onGuideWait: onGuideWait);
    onProgress(early);
    if (const bool.fromEnvironment('IPTV_PROFILE_SPORTS')) {
      debugPrint(
          'IPTV_SPORTS hot_complete events=${hot.length} score_events=${hot.where((g) => !g.isGuideEvent).length} matched=${early.values.where((m) => m.isNotEmpty).length}');
    }
    final hotKeys = hot.map(SportsChannelPicks.eventKey).toSet();
    final remaining = games
        .where((g) => !hotKeys.contains(SportsChannelPicks.eventKey(g)))
        .toList();
    final later = await _matchDay(remaining, picks,
        limit: limit,
        includePossible: includePossible,
        onProgress: (partial) => onProgress({...early, ...partial}),
        onStatus: (update) => stage(update, hot.length),
        onGuideWait: onGuideWait);
    return _resolveFeedConflicts({...early, ...later}, games);
  }

  static bool isReadyToWatch(SportsGame g, DateTime now) =>
      g.state == GameState.live ||
      isF1BuildUp(g, now) ||
      (g.state == GameState.pre &&
          g.start.difference(now) >= const Duration(minutes: -15) &&
          g.start.difference(now) <= const Duration(minutes: 45));

  Future<Map<String, List<ChannelMatch>>> _matchDay(
      List<SportsGame> games, SportsMatchPicks picks,
      {int limit = 8,
      bool includeGuide = true,
      bool includePossible = false,
      bool currentOnly = false,
      void Function(Map<String, List<ChannelMatch>> matches)? onProgress,
      void Function(SportsWorkProgress)? onStatus,
      void Function()? onGuideWait}) async {
    final progress = SportsProgressReporter(onStatus);
    progress.report(
        includeGuide ? SportsWorkStage.guide : SportsWorkStage.matching);
    await _prepareQueue;
    final now = _clock();
    var expired = false;
    _eventMatchAge.removeWhere((key, at) {
      if (!now.isBefore(at) &&
          now.difference(at) < const Duration(minutes: 5) &&
          _eventMatchUntil[key]?.isAfter(now) == true) {
        return false;
      }
      _eventMatchCache.remove(key);
      _eventMatchUntil.remove(key);
      _eventGuideEvidence.remove(key);
      expired = true;
      return true;
    });
    if (expired) _matchCache.clear();
    final allGames = games;
    _knownTennisTerms
        .removeWhere((_, at) => now.difference(at) > const Duration(hours: 24));
    for (final g in games.where((g) => g.league.kind == SportsKind.tennis)) {
      for (final term in _MatchTerms._eventTerms(g)) {
        _knownTennisTerms[term] = now;
      }
    }
    while (_knownTennisTerms.length > 256) {
      _knownTennisTerms.remove(_knownTennisTerms.keys.first);
    }
    final tennisTerms = _knownTennisTerms.keys.toList()..sort();
    final tennisIdentity = jsonEncode(tennisTerms);
    final generation = jsonEncode([
      _preparedFor,
      _epg.lastUpdated?.millisecondsSinceEpoch,
      _epg is _WorkerGuide && !currentOnly
          ? _epg.queryRevision
          : _epg.changeRevision,
      limit,
      includePossible,
      if (currentOnly) 'current-guide-preview',
    ]);
    final eventKeys = {
      for (final g in games)
        SportsChannelPicks.eventKey(g):
            '$generation:${g.league.kind == SportsKind.tennis ? tennisIdentity : ''}:${matchingIdentity(g, picks)}',
    };
    DateTime batchExpiry() {
      var until = now.add(const Duration(minutes: 5));
      for (final g in allGames) {
        final key = eventKeys[SportsChannelPicks.eventKey(g)];
        for (final date in [
          _gameBoundary(g, now),
          _eventMatchUntil['full:$key'],
          if (!includeGuide) _eventMatchUntil['quick:$key']
        ]) {
          if (date != null && date.isBefore(until)) until = date;
        }
      }
      return until;
    }

    final cacheKey = eventKeys.values.join('\u0001');
    final fullHit = _matchCache['full:$cacheKey'];
    final hit =
        fullHit ?? (includeGuide ? null : _matchCache['quick:$cacheKey']);
    if (hit != null &&
        !now.isBefore(hit.$2) &&
        now.difference(hit.$2) < const Duration(minutes: 5) &&
        now.isBefore(hit.$3)) {
      return hit.$1;
    }
    final indexVersion = _preparedFor;
    final out = <String, List<ChannelMatch>>{};
    if (games.isEmpty) return out;
    final missing = <SportsGame>[];
    final disk = !currentOnly &&
            includeGuide &&
            _epg is _WorkerGuide &&
            (_epg).diskCacheAllowed
        ? _diskCache
        : null;
    if (disk != null) await disk.load(now);
    String diskKey(SportsGame game) => sha256
        .convert(utf8.encode(jsonEncode([
          11, // Matching semantics version; do not restore older decisions.
          // Both digests are deterministic, so a restart with the same
          // catalogue and guide lands on the same entry instead of re-deriving
          // the whole board.
          _catalogueFingerprint,
          (_epg as _WorkerGuide).fingerprint,
          limit,
          includePossible,
          if (game.league.kind == SportsKind.tennis) tennisIdentity,
          matchingIdentity(game, picks)
        ])))
        .toString();
    for (final game in games) {
      final id = SportsChannelPicks.eventKey(game);
      final key = eventKeys[id]!;
      if (game.isGuideEvent) {
        out[id] = _guideMatches(game, picks).take(math.max(0, limit)).toList();
        continue;
      }
      var cached = _eventMatchCache['full:$key'] ??
          (includeGuide ? null : _eventMatchCache['quick:$key']);
      if (cached == null && disk != null) {
        final stored = disk.read(diskKey(game), now);
        if (stored != null) {
          cached = _decodeStoredMatches(stored.rows);
          if (cached != null) {
            _eventMatchCache['full:$key'] = cached;
            _eventMatchAge['full:$key'] = stored.savedAt;
            _eventMatchUntil['full:$key'] = stored.expiresAt;
          }
        }
      }
      if (cached != null) {
        out[id] = cached;
      } else {
        missing.add(game);
      }
    }
    if (missing.isEmpty) {
      final resolved = _resolveFeedConflicts(out, allGames);
      _matchCache['${includeGuide ? 'full' : 'quick'}:$cacheKey'] =
          (resolved, now, batchExpiry());
      while (_matchCache.length > 8) {
        _matchCache.remove(_matchCache.keys.first);
      }
      return resolved;
    }
    // Make completed events browsable while their peers are still checking.
    // Until shared-feed owners are known, keep confidence provisional.
    final tennisKeys = allGames
        .where((g) => g.league.kind == SportsKind.tennis)
        .map(SportsChannelPicks.eventKey)
        .toSet();
    final liveSingleKeys = allGames
        .where((g) => g.state == GameState.live && !g.league.isField)
        .map(SportsChannelPicks.eventKey)
        .toSet();
    final progressClock = Stopwatch()..start();
    var publishedFirstMatch = false;
    Map<String, int>? pendingExactFeeds;
    final exactFeedsByEvent = <String, Set<String>>{};
    String feed(Channel channel) =>
        channel.epgId.isEmpty ? channel.id : normalizeEpgId(channel.epgId);
    bool exactReady(ChannelMatch match) =>
        (match.reason == MatchReason.guide ||
            match.reason == MatchReason.name) &&
        pendingExactFeeds != null &&
        !pendingExactFeeds.containsKey(feed(match.channel));
    void publishProgress() {
      if (onProgress == null) return;
      final checked = _resolveFeedConflicts(out, allGames);
      final incomplete = liveSingleKeys.any((key) => !out.containsKey(key));
      List<ChannelMatch> progressMatches(
          String key, List<ChannelMatch> matches) {
        bool pending(ChannelMatch m) =>
            m.isConfident && m.reason != MatchReason.pick && !exactReady(m);
        if (!incomplete ||
            !liveSingleKeys.contains(key) ||
            !matches.any(pending)) {
          return matches;
        }
        return [
          for (final match in matches)
            if (pending(match))
              ChannelMatch(
                  match.channel,
                  tennisKeys.contains(key)
                      ? MatchReason.tournament
                      : MatchReason.league,
                  math.min(match.score, 300),
                  detail: 'Checking other live fixtures',
                  programme: match.programme,
                  supportingBroadcasts: match.supportingBroadcasts)
            else
              match
        ];
      }

      onProgress({
        for (final entry in checked.entries)
          entry.key: progressMatches(entry.key, entry.value)
      });
      if (out.values.any((matches) => matches.isNotEmpty)) {
        publishedFirstMatch = true;
      }
      progressClock.reset();
    }

    if (out.isNotEmpty) publishProgress();
    // Work on watchable fixtures before completed/far-future ones. This only
    // changes processing order, not event ordering or the evidence considered.
    int readiness(SportsGame game) => game.isLive
        ? 0
        : game.state == GameState.pre &&
                game.start.isBefore(now.add(const Duration(hours: 2)))
            ? 1
            : game.state == GameState.post
                ? 3
                : 2;
    final orderedMissing = missing.indexed.toList()
      ..sort((a, b) {
        final priority = readiness(a.$2).compareTo(readiness(b.$2));
        return priority != 0 ? priority : a.$1.compareTo(b.$1);
      });
    games = orderedMissing.map((entry) => entry.$2).toList();

    final contexts = {for (final g in games) g: _MatchTerms(g, tennisTerms)};
    // Query the local guide once, with deduplicated discriminating words.
    // Unlike whole SQL phrases, these also find punctuation/reversed names.
    // Retrieval needs one discriminating group per team game, not every
    // group: per-game scoring only examines rows the first group's postings
    // (plus codes) can reach, and any row it can accept names that group. A
    // shared "seattle" serves both a Kraken and a Seahawks game; each
    // game's own check then claims only its rows. Event/league/sport
    // vocabulary stays: generic coverage rows name no team at all. Tennis
    // and fights keep every group: a row naming one side can still identify
    // the fixture through its court or card.
    final raw = <String>{};
    // Matchup codes stay separate from the deduplicated words below: "uta" is
    // contained in "utah", so the containment pass would drop the very term a
    // compact guide title ("7pm UTA @ MTL") actually uses.
    final compactCodes = <String>{};
    for (final g in games) {
      final context = contexts[g]!;
      final retrievalGroups =
          g.league.kind == SportsKind.team && context.nameGroups.isNotEmpty
              ? [context.nameGroups.first]
              : context.nameGroups;
      for (final phrase in [
        ...retrievalGroups.expand((group) => group),
        ...context.all,
      ]) {
        final words = phrase
            .trim()
            .split(' ')
            .where((w) => w.length >= 3)
            .toList()
          ..sort((a, b) => b.length.compareTo(a.length));
        if (words.isNotEmpty) raw.add(words.first);
      }
      // Compact fixture titles name both sides by code alone
      // ("7pm UTA @ MTL"); retrieval must reach them before the scorer can.
      for (final code in [g.home.abbreviation, g.away.abbreviation]) {
        final term = code.trim().toLowerCase();
        if (term.length >= 3) compactCodes.add(term);
      }
      // SQLite LIKE does not fold accents. Keep the original surname too.
      for (final name in [g.home.name, g.home.shortName]) {
        final last = name.toLowerCase().split(RegExp(r'[\s-]+')).last;
        if (last.length >= 3) raw.add(last);
      }
    }
    final byLength = raw.toList()..sort((a, b) => a.length.compareTo(b.length));
    final terms = <String>{};
    for (final t in byLength) {
      if (!terms.any(t.contains)) terms.add(t);
    }
    terms.addAll(compactCodes);
    // Both exact and coverage scoring require stop > the game's reference.
    // Query by overlap from that boundary: a program that started hours ago
    // is still included if it runs across the reference. Keep the full upper
    // window for delayed tennis, fight cards and all-day events.
    var earliest = _guideReference(games.first, now);
    var latest = _guideWindow(games.first).$2;
    for (final g in games) {
      final from = _guideReference(g, now);
      final to = _guideWindow(g).$2;
      if (from.isBefore(earliest)) earliest = from;
      if (to.isAfter(latest)) latest = to;
    }
    progress.report(SportsWorkStage.guide);
    Future<List<EpgProgram>> currentRows(Iterable<String> ids,
        {SportsTitleMatcher? titles}) async {
      final result = <EpgProgram>[];
      final slice = Stopwatch()..start();
      for (final id in ids) {
        for (final p in [_epg.getCurrentProgram(id), _epg.getNextProgram(id)]) {
          if (p != null &&
              p.stop.isAfter(earliest) &&
              p.start.isBefore(latest) &&
              (titles?.matches(p.title) ?? true)) {
            result.add(p);
          }
        }
        if (slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      return result;
    }

    Future<List<EpgProgram>> tennisGuide() async {
      var tennisProgrammes = const <EpgProgram>[];
      if (includeGuide &&
          _tennisGuideIds.isNotEmpty &&
          games.any((g) => g.league.kind == SportsKind.tennis)) {
        final key = '$_preparedFor|$_guideQueryRevision|${_epg.lastUpdated}|'
            '${earliest.millisecondsSinceEpoch ~/ 3600000}|'
            '${latest.millisecondsSinceEpoch ~/ 3600000}|'
            '${now.millisecondsSinceEpoch ~/ 600000}';
        try {
          tennisProgrammes = currentOnly
              ? await currentRows(_tennisGuideIds)
              : await (_tennisGuideCache[key] ??=
                  _epg.findSportsProgrammesForChannels(
                      _tennisGuideIds,
                      DateTime.fromMillisecondsSinceEpoch(
                          earliest.millisecondsSinceEpoch ~/ 3600000 * 3600000),
                      DateTime.fromMillisecondsSinceEpoch(
                          (latest.millisecondsSinceEpoch ~/ 3600000 + 1) *
                              3600000)));
        } catch (_) {
          _tennisGuideCache.remove(key);
          rethrow;
        }
        while (_tennisGuideCache.length > 4) {
          _tennisGuideCache.remove(_tennisGuideCache.keys.first);
        }
      }
      return tennisProgrammes;
    }

    // Start the local reads before optional current-guide suggestions. The
    // database can run while the worker scores its snapshot. Capture failures
    // immediately, even if the preview is still running when a read fails.
    var guideReady = false;
    final guideRead = Future.wait<List<EpgProgram>>([
      !includeGuide || _byEpgId.isEmpty
          ? Future.value(const <EpgProgram>[])
          : currentOnly
              ? currentRows(_byEpgId.keys, titles: SportsTitleMatcher(terms))
              : _guideHits(earliest, latest, terms),
      tennisGuide(),
    ]).then<Object>((rows) {
      guideReady = true;
      return rows;
    }, onError: (Object error, StackTrace stack) {
      guideReady = true;
      return AsyncError(error, stack);
    });
    if (!currentOnly && includeGuide && _epg is _WorkerGuide) {
      await Future<void>.delayed(Duration.zero);
    }
    // The worker already owns current/next guide metadata. Use it to make
    // live/soon events selectable before the full-day SQL search completes.
    // These are provisional results with a separate cache namespace; they
    // cannot satisfy, replace or pollute the authoritative full-schedule pass.
    if (!guideReady &&
        !currentOnly &&
        includeGuide &&
        onProgress != null &&
        _epg is _WorkerGuide &&
        (_epg).current.isNotEmpty) {
      final ready = missing
          .where((g) =>
              g.isLive ||
              isF1BuildUp(g, now) ||
              (g.state == GameState.pre &&
                  g.start.difference(now) >= const Duration(minutes: -15) &&
                  g.start.difference(now) <= const Duration(minutes: 45)))
          .toList();
      if (ready.isNotEmpty) {
        final audit = const bool.fromEnvironment('IPTV_PROFILE_SPORTS')
            ? (Stopwatch()..start())
            : null;
        void publishCurrentPreview(Map<String, List<ChannelMatch>> early) {
          // Cached peers also await this cohort's conflict check. Overlaying
          // raw `out` after conversion would restore their old confidence.
          final provisional = <String, List<ChannelMatch>>{
            for (final entry in {...early, ...out}.entries)
              if (entry.value.isNotEmpty)
                entry.key: [
                  for (final match in entry.value)
                    if (!match.isConfident || match.reason == MatchReason.pick)
                      match
                    else
                      ChannelMatch(match.channel, MatchReason.league,
                          math.min(match.score, 300),
                          detail: 'Current guide · checking full schedule',
                          programme: match.programme,
                          supportingBroadcasts: match.supportingBroadcasts)
                ],
          };
          if (provisional.isNotEmpty) onProgress(provisional);
        }

        final early = await _matchDay(ready, picks,
            limit: limit,
            includePossible: includePossible,
            currentOnly: true,
            onProgress: publishCurrentPreview);
        publishCurrentPreview(early);
        if (audit != null) {
          debugPrint(
              'IPTV_SPORTS current_preview events=${ready.length} matched=${early.values.where((rows) => rows.isNotEmpty).length} ms=${audit.elapsedMilliseconds}');
        }
      }
    }
    // The first current-guide preview has had its turn, including an empty
    // preview. Discovery may now use this worker while the SQL result is pending.
    onGuideWait?.call();
    final readResult = await guideRead;
    if (readResult is AsyncError) {
      Error.throwWithStackTrace(readResult.error, readResult.stackTrace);
    }
    final guideResults = readResult as List<List<EpgProgram>>;
    final titleProgrammes = guideResults[0];
    final tennisProgrammes = guideResults[1];
    // Recursive preview scoring has its own coverage. Publish full coverage
    // only after it returns, so a fast SQL reply cannot be overwritten by it.
    if (includeGuide &&
        _tennisGuideIds.isNotEmpty &&
        games.any((g) => g.league.kind == SportsKind.tennis)) {
      _tennisGuideCoverage.clear();
      for (final p in tennisProgrammes) {
        (_tennisGuideCoverage[p.channelId] ??= []).add(p);
      }
    }
    // Now/next metadata is already in memory. Reuse the bounded synopsis
    // candidates across progressive batches, expiring at real slot turnover.
    final synopsisProgrammes = includeGuide &&
            games.any((g) => g.league.kind == SportsKind.team)
        ? (await _synopsisProgrammes(now))
            .where((p) => p.stop.isAfter(earliest) && p.start.isBefore(latest))
        : const <EpgProgram>[];
    // Cached title reads may cover a much wider day than this batch. Retain
    // every scoring reference and the existing cache-boundary margin, without
    // rebuilding postings for unrelated hours from a reusable broad result.
    var indexFrom = earliest, indexTo = latest;
    for (final game in games) {
      final reference = _guideReference(game, now);
      if (reference.isBefore(indexFrom)) indexFrom = reference;
      final boundary = reference.add(const Duration(minutes: 35));
      if (boundary.isAfter(indexTo)) indexTo = boundary;
    }
    indexFrom = DateTime.fromMillisecondsSinceEpoch(
        indexFrom.millisecondsSinceEpoch ~/ 3600000 * 3600000,
        isUtc: true);
    indexTo = DateTime.fromMillisecondsSinceEpoch(
        (indexTo.millisecondsSinceEpoch ~/ 3600000 + 1) * 3600000,
        isUtc: true);
    final programmes = <String, EpgProgram>{
      for (final rows in [
        titleProgrammes,
        tennisProgrammes,
        synopsisProgrammes
      ])
        for (final p in rows)
          if (p.stop.isAfter(indexFrom) &&
              p.start.isBefore(indexTo) &&
              _byEpgId.containsKey(normalizeEpgId(p.channelId)))
            '${p.channelId}|${p.start.millisecondsSinceEpoch}': p,
    }.values.toList();
    if (indexVersion != _preparedFor) {
      return matchDay(allGames, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onProgress: onProgress,
          onStatus: onStatus);
    }
    final preparation = _prepareQueue;
    final prepared = await _prepareProgrammes(programmes, indexVersion,
        progress: progress, reuseText: !currentOnly && includeGuide);
    // A replacement may still be building and not have published its version.
    // Retry through matchDay's preparation gate before using either catalogue.
    if (prepared == null ||
        indexVersion != _preparedFor ||
        !identical(preparation, _prepareQueue)) {
      return matchDay(allGames, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onProgress: onProgress,
          onStatus: onStatus);
    }
    final titles = prepared.titles;
    final guideIdentities = prepared.identities;
    final programmesByChannel = prepared.byChannel;
    final titleIndex = prepared.words;
    final courtIndex = prepared.courts;
    final coverageKinds = <EpgProgram, bool>{};
    bool recorded(EpgProgram p) =>
        coverageKinds.putIfAbsent(p, () => _nonLiveCoverage(p));
    final slice = Stopwatch()..start();
    // A busy tournament shares context/postings between all its matches.
    // Score changes reuse the whole result; no games × entire-guide scan.
    final nameHits = <String, Set<int>>{};
    final guideHits = <String, Set<int>>{};
    Set<int> candidates(List<String> phrases, {bool guide = false}) {
      final cache = guide ? guideHits : nameHits;
      return cache.putIfAbsent(
          phrases.join('\u0001'),
          () => guide
              ? _naming(phrases, guideIdentities, titleIndex)
              : _channelsNaming(phrases));
    }

    Set<int> eventProgrammeCandidates(SportsGame game, _MatchTerms context) => {
          ...candidates(
              context.nameGroups.isEmpty ? [] : context.nameGroups.first,
              guide: true),
          // Compact titles name both sides by code only ("7pm UTA @ MTL").
          if (game.league.kind == SportsKind.team)
            ...candidates(
                _nameGroups(game, shortCodes: true).expand((g) => g).toList(),
                guide: true),
          if (context.fightCard != null)
            ...candidates(context.event, guide: true),
          if (game.league.kind == SportsKind.tennis)
            ...courtIndex[_MatchTerms._court(
                    sportsNormalize(game.event?.court ?? ''))] ??
                const <int>[],
        };

    // Only exact name/guide assignments can displace another exact owner.
    // Build a conservative upper bound from the scorer's own postings, never
    // a second fuzzy matcher. Unrelated live fixtures then need not delay a
    // verified channel. Broadcaster/listing suggestions still await the cohort.
    if (onProgress != null &&
        includeGuide &&
        !currentOnly &&
        liveSingleKeys.length > 1) {
      final pending = <String, int>{};
      var memberships = 0, bounded = true;
      for (final game in games) {
        final key = SportsChannelPicks.eventKey(game);
        if (!liveSingleKeys.contains(key)) continue;
        final context = contexts[game]!;
        final feeds = <String>{};
        // Name scoring intersects all opponent groups. Its first group is a
        // safe superset, including aliases and duplicate-quality channels.
        for (final i in candidates(
            context.nameGroups.isEmpty ? [] : context.nameGroups.first)) {
          feeds.add(feed(_channels[i]));
        }
        for (final i in eventProgrammeCandidates(game, context)) {
          for (final channel
              in _byEpgId[normalizeEpgId(programmes[i].channelId)] ??
                  const <int>[]) {
            feeds.add(feed(_channels[channel]));
          }
        }
        for (final programme in game.guideProgrammes) {
          for (final i in _byEpgId[normalizeEpgId(programme.channelId)] ??
              const <int>[]) {
            feeds.add(feed(_channels[i]));
          }
        }
        memberships += feeds.length;
        if (memberships > 65536) {
          bounded = false;
          break;
        }
        exactFeedsByEvent[key] = feeds;
        for (final id in feeds) {
          pending[id] = (pending[id] ?? 0) + 1;
        }
        if (slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      if (bounded) {
        pendingExactFeeds = pending;
      } else {
        // A very broad alias cannot grow an unbounded dependency graph.
        exactFeedsByEvent.clear();
      }
    }

    final timedCoverage = <(String, int), Set<int>>{};
    Set<int> coverageCandidates(List<String> phrases, DateTime reference) {
      final hour = reference.millisecondsSinceEpoch ~/ 3600000;
      final key = (phrases.join('\u0001'), hour);
      return timedCoverage.putIfAbsent(key, () {
        return candidates(phrases, guide: true)
            .where((i) => prepared.times.containsHour(i, hour))
            .toSet();
      });
    }

    final sharedCoverage = <String,
        ({List<ChannelMatch> matches, Set<int> blocked, DateTime until})>{};
    final validUntil = <String, DateTime>{};
    progress.report(SportsWorkStage.matching,
        completed: out.length, total: allGames.length);
    // Shared coverage can read evidence for several fixtures together. Track
    // the complete scoring batch so those dependencies cannot be lost when a
    // later fixture reuses an earlier fixture's coverage calculation.
    final reads = includeGuide && !currentOnly && _epg is _WorkerGuide
        ? _epg.reads
        : null;
    reads?.begin();
    for (final g in games) {
      if (slice.elapsedMilliseconds >= _workSliceMs) {
        await Future<void>.delayed(Duration.zero);
        if (indexVersion != _preparedFor) {
          return matchDay(allGames, picks,
              limit: limit,
              includeGuide: includeGuide,
              includePossible: includePossible,
              onProgress: onProgress,
              onStatus: onStatus);
        }
        slice.reset();
      }
      var until = _gameBoundary(g, now);
      void evidence(EpgProgram? p) {
        if (p == null) return;
        for (final date in [
          p.start.subtract(const Duration(minutes: 30)),
          p.start,
          p.stop
        ]) {
          if (date.isAfter(now) && date.isBefore(until)) until = date;
        }
      }

      void channelEvidence(int index) {
        final id = _channels[index].epgId;
        evidence(_epg.getCurrentProgram(id));
        evidence(_epg.getNextProgram(id));
      }

      final found = <String, ChannelMatch>{};
      void add(int index, MatchReason reason, int score,
          [String? detail, EpgProgram? programme]) {
        if (_excluded.contains(index)) return;
        channelEvidence(index);
        final c = _channels[index];
        final existing = found[c.id];
        if (existing == null || existing.score < score) {
          found[c.id] = ChannelMatch(c, reason, score,
              detail: detail, programme: programme);
        }
      }

      final rejectedKeys = picks is SportsMatchRejections
          ? (picks as SportsMatchRejections).rejectedKeysFor(g)
          : <String>{};
      final picked = picks.channelIdFor(g);
      if (picked != null) {
        final i = _byId[picked];
        if (i != null) add(i, MatchReason.pick, 1000);
      }
      final feeds = picks is SportsMatchTeamFeeds
          ? picks as SportsMatchTeamFeeds
          : null;
      void finish() {
        final key = SportsChannelPicks.eventKey(g);
        out[key] = _rankMatches(found.values.where(
                (m) => !sportsChannelRejected(rejectedKeys, m.channel.id,
                    m.programme ?? _epg.getCurrentProgram(m.channel.epgId))))
            .take(math.max(0, limit))
            .toList();
        for (final id in exactFeedsByEvent.remove(key) ?? const <String>{}) {
          final count = pendingExactFeeds![id]!;
          if (count == 1) {
            pendingExactFeeds.remove(id);
          } else {
            pendingExactFeeds[id] = count - 1;
          }
        }
        validUntil[key] = until;
        progress.report(SportsWorkStage.matching,
            completed: out.length, total: allGames.length);
        // Publish the first usable result immediately, then coalesce nearby
        // completions so visible cards do not rebuild for every scored event.
        if ((!publishedFirstMatch && found.isNotEmpty) ||
            progressClock.elapsedMilliseconds >= 150) {
          publishProgress();
        }
      }

      // A saved team feed is the viewer's standing answer for this team, so it
      // is emitted without scoring the fixture at all - no name groups, no
      // guide query. A rejection still wins (that feed is skipped), and a
      // mapping whose channel has gone falls through to ordinary matching.
      if (feeds != null) {
        var score = 1000;
        for (final team in [g.home, g.away]) {
          final id = feeds.teamFeedFor(g, team);
          final i = id == null ? null : _byId[id];
          if (i == null || _excluded.contains(i)) continue;
          final programme = _epg.getCurrentProgram(_channels[i].epgId);
          if (sportsChannelRejected(rejectedKeys, _channels[i].id, programme)) {
            continue;
          }
          add(i, MatchReason.teamFeed, score, team.name);
          // Home first: the second feed ranks one point lower, so the sort
          // cannot order the two mapped sides arbitrarily.
          score = 999;
        }
        if (found.values.any((m) => m.reason == MatchReason.teamFeed)) {
          finish();
          continue;
        }
      }
      final context = contexts[g]!;
      final groups = context.nameGroups;
      // Labels pair both teams, so two-letter codes are admitted here only.
      final labelGroups = _nameGroups(g, shortCodes: true);
      Set<int>? named;
      for (final group in labelGroups) {
        final hits = candidates(group);
        named = named == null ? hits : named.intersection(hits);
        if (named.isEmpty) break;
      }
      final exact = <int>{};
      // A rename must not hide a channel the provider named well: verify
      // the pre-rename name too when the display name does not fit.
      bool fitsName(String text) =>
          !context.conflicts(g, text) &&
          _opponentsFit(g, labelGroups, text, allowUnqualifiedCodes: true);
      for (final i in named ?? const <int>{}) {
        channelEvidence(i);
        if (!_eligible(i, g)) continue;
        var text = _names[i];
        // Tennis exactness reads the provider's own wording (commas, both
        // names in order), so it gets the raw name, not the normalized text.
        var raw = _channels[i].name;
        if (!fitsName(text)) {
          final original = _originalNames[i];
          final originalRaw = _channels[i].originalName;
          if (original.isEmpty || originalRaw == null || !fitsName(original)) {
            continue;
          }
          text = original;
          raw = originalRaw;
        }
        if (g.league.kind == SportsKind.tennis &&
            !tennisProgrammeIsExact(
                g,
                EpgProgram(
                    channelId: '',
                    title: raw,
                    start: g.start,
                    stop: g.start.add(const Duration(hours: 12))))) {
          continue;
        }
        final hints = _channelHints(i);
        exact.add(i);
        final fullNames = groups
            .where((group) => group.any((phrase) =>
                phrase
                        .trim()
                        .split(' ')
                        .where((word) => word.length > 1)
                        .length >
                    1 &&
                text.contains(phrase)))
            .length;
        add(i, MatchReason.name,
            420 + (hints.date != null ? 20 : 0) + fullNames * 10 + hints.bias);
      }
      // A provider may name a fixture by both places ("New England vs.
      // Philadelphia") while the scoreboard publishes the clubs' full names.
      // Accepted only when *both* sides are named by place: a label that pairs
      // one place with another club's full name ("Adelaide vs Lion City
      // Sailors") is that club's feed, not this one, which is why a bare place
      // is never evidence on its own.
      final places = _placeGroups(g);
      if (places != null) {
        Set<int>? byPlace;
        for (final group in places) {
          final hits = candidates(group);
          byPlace = byPlace == null ? hits : byPlace.intersection(hits);
          if (byPlace.isEmpty) break;
        }
        final strictGroups = _nameGroups(g);
        for (final i in byPlace ?? const <int>{}) {
          if (found.containsKey(_channels[i].id) || !_eligible(i, g)) continue;
          final text = _names[i];
          if (context.conflicts(g, text) ||
              strictGroups.any((group) => group.any(text.contains))) {
            continue;
          }
          exact.add(i);
          add(i, MatchReason.name, 400 + _channelHints(i).bias);
        }
      }
      final (_, to) = _guideWindow(g);
      final reference = _guideReference(g, now);
      final sharedKey = jsonEncode([
        g.league.id,
        g.league.allowSportOnlySuggestions,
        g.start.millisecondsSinceEpoch,
        g.end?.millisecondsSinceEpoch,
        g.state.name,
        context.all,
        g.event?.court,
        g.event?.session,
      ]);
      var shared = sharedCoverage[sharedKey];
      if (shared == null) {
        final common = <String, ChannelMatch>{};
        final blocked = <int>{};
        void addCommon(int i, MatchReason reason, int score,
            [String? detail, EpgProgram? programme]) {
          final channel = _channels[i];
          if (score > (common[channel.id]?.score ?? -1)) {
            common[channel.id] = ChannelMatch(channel, reason, score,
                detail: detail, programme: programme);
          }
        }

        for (final i in candidates(context.all)) {
          channelEvidence(i);
          if (slice.elapsedMilliseconds >= _workSliceMs) {
            await Future<void>.delayed(Duration.zero);
            if (indexVersion != _preparedFor) {
              return matchDay(allGames, picks,
                  limit: limit,
                  includeGuide: includeGuide,
                  includePossible: includePossible,
                  onProgress: onProgress,
                  onStatus: onStatus);
            }
            slice.reset();
          }
          if (!_eligible(i, g)) continue;
          final hints = _channelHints(i);
          final coverage = context.coverage(g, _names[i],
              group: hints.group,
              guide: false,
              persistent: hints.persistent,
              allowTeamCoverage: includePossible);
          if (coverage != null) {
            // A league or sport channel whose own category names this fixture
            // is a known feed, so it outranks guide text rather than sitting
            // among the "possible" guesses. Specific tournament coverage and
            // every other reason keep the evidence they were scored on.
            // A channel that is the league's own network ("NHL Network") names
            // the league, never a fixture, so its category cannot promote it to
            // confident coverage for every game in the league.
            // A Formula One feed is only known coverage once its build-up
            // window opens: an hour and a half before lights out the race is
            // not on air, so an F1 channel is still just a possible guess.
            final f1WindowOpen = !isFormulaOne(g) ||
                g.state != GameState.pre ||
                isF1BuildUp(g, now);
            final category = (coverage.reason == MatchReason.league ||
                        coverage.reason == MatchReason.sport) &&
                    !context.isLeagueBrand(_names[i]) &&
                    f1WindowOpen
                ? context.categoryScore(hints.group)
                : null;
            final sameDay = hints.date != null &&
                hints.date!.month == g.start.month &&
                hints.date!.day == g.start.day;
            addCommon(
                i,
                category == null ? coverage.reason : MatchReason.category,
                math.max(coverage.score, category ?? 0) +
                    hints.bias +
                    (hints.date == null
                        ? 0
                        : sameDay
                            ? 15
                            : -35),
                coverage.reason == MatchReason.tournament
                    ? g.event?.title
                    : null);
          }
        }
        for (final pIndex in coverageCandidates(context.all, reference)) {
          if (slice.elapsedMilliseconds >= _workSliceMs) {
            await Future<void>.delayed(Duration.zero);
            if (indexVersion != _preparedFor) {
              return matchDay(allGames, picks,
                  limit: limit,
                  includeGuide: includeGuide,
                  includePossible: includePossible,
                  onProgress: onProgress,
                  onStatus: onStatus);
            }
            slice.reset();
          }
          final p = programmes[pIndex];
          evidence(p);
          final start = p.start.toUtc();
          if (start.isAfter(reference.add(const Duration(minutes: 30))) ||
              !p.stop.toUtc().isAfter(reference)) {
            continue;
          }
          final title = (g.league.kind == SportsKind.team ||
                  g.league.kind == SportsKind.tennis ||
                  g.league.kind == SportsKind.racing)
              ? guideIdentities[pIndex]
              : titles[pIndex];
          final indices =
              _byEpgId[normalizeEpgId(p.channelId)] ?? const <int>[];
          if ((g.state != GameState.post && recorded(p)) ||
              context.conflicts(g, title) ||
              _otherFixture(title)) {
            blocked.addAll(indices);
            continue;
          }
          for (final i in indices) {
            if (!_eligible(i, g)) continue;
            final hints = _channelHints(i);
            final coverage = context.coverage(g, title,
                group: '${hints.group}${_names[i]}',
                guide: true,
                persistent: true,
                allowTeamCoverage: includePossible);
            if (coverage == null) continue;
            final diff = start.isBefore(g.start)
                ? 0
                : start.difference(g.start).inMinutes;
            addCommon(
                i,
                coverage.reason,
                coverage.score - math.min(diff, 60) ~/ 6 + hints.bias,
                p.title,
                p);
          }
        }
        common.removeWhere(
            (_, match) => blocked.contains(_byId[match.channel.id]));
        shared = (
          matches:
              _rankMatches(common.values).take(math.max(0, limit)).toList(),
          blocked: blocked,
          until: until,
        );
        sharedCoverage[sharedKey] = shared;
      }
      if (shared.until.isBefore(until)) until = shared.until;
      for (final match in shared.matches) {
        add(_byId[match.channel.id]!, match.reason, match.score, match.detail,
            match.programme);
      }
      // Only opponent/event-specific postings need examining per individual
      // match. General tournament and sport coverage was scored once above.
      final eventProgrammes = eventProgrammeCandidates(g, context);
      for (final pIndex in eventProgrammes) {
        if (slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          if (indexVersion != _preparedFor) {
            return matchDay(allGames, picks,
                limit: limit,
                includeGuide: includeGuide,
                includePossible: includePossible,
                onProgress: onProgress,
                onStatus: onStatus);
          }
          slice.reset();
        }
        final p = programmes[pIndex];
        evidence(p);
        final start = p.start.toUtc();
        if (!p.stop.toUtc().isAfter(reference) || !start.isBefore(to)) continue;
        final title = titles[pIndex];
        final identity = (g.league.kind == SportsKind.team ||
                g.league.kind == SportsKind.tennis ||
                g.league.kind == SportsKind.racing)
            ? guideIdentities[pIndex]
            : title;
        if (g.league.kind != SportsKind.tennis) {
          final date = _dateInName(title);
          if (date != null && !_dateFitsEvent(date, g)) continue;
          if (g.league.kind == SportsKind.team &&
              identity != title &&
              !context.synopsisNamesFixture(_guideDescription(p))) {
            continue;
          }
        }
        final sameFightCard = context.fightCard != null &&
            context.fightCard == _numberedFightCard(title);
        // The programme's own feed can supply the league: a channel grouped
        // under "Hockey" listing "7pm UTA @ MTL" identifies the NHL fixture
        // as surely as a title that spells the league out.
        final feedContext = [
          for (final i
              in _byEpgId[normalizeEpgId(p.channelId)] ?? const <int>[])
            '${sportsNormalize(_channels[i].group)} ${_names[i]}'
        ].join(' ');
        final codeGroups = _nameGroups(g, shortCodes: true);
        if ((!sameFightCard &&
                (g.league.kind == SportsKind.tennis
                    ? !tennisProgrammeIsExact(g, p)
                    : groups.isEmpty ||
                        !(_opponentsFit(g, groups, identity,
                                qualification: feedContext) ||
                            _opponentsFit(g, codeGroups, identity,
                                qualification: feedContext,
                                allowUnqualifiedCodes: true)))) ||
            context.conflicts(g, identity) ||
            (g.state != GameState.post && recorded(p))) {
          continue;
        }
        if (g.league.kind == SportsKind.tennis &&
            !_opponentsFit(g, groups, identity) &&
            tennisTerms.any((term) =>
                !context.event.contains(term) && identity.contains(term))) {
          // A combined session naming another known tournament cannot
          // identify a single court feed, even when our tournament is named.
          continue;
        }
        for (final i
            in _byEpgId[normalizeEpgId(p.channelId)] ?? const <int>[]) {
          if (!_exactGuideEligible(i, g, p)) continue;
          final diff = g.end != null || start.isBefore(g.start)
              ? 0
              : start.difference(g.start).inMinutes.abs();
          add(
              i,
              g.state == GameState.live && start.isAfter(reference)
                  ? (g.league.kind == SportsKind.team
                      ? MatchReason.league
                      : MatchReason.tournament)
                  : MatchReason.guide,
              (start.isAfter(reference.add(const Duration(minutes: 30)))
                      ? 380
                      : 500) +
                  (exact.contains(i) ? 60 : 0) -
                  (identity == title ? 0 : 15) -
                  math.min(diff, 60) ~/ 6 +
                  _channelHints(i).bias,
              identity == title ? p.title : _guideDescription(p),
              p);
        }
      }
      // Only broadcasters explicitly supplied by the scoreboard. Quality
      // labels and ESPN 2/ESPN2 normalize; ESPN+ never turns into ESPN.
      final scoreboard = g.scoreboardBroadcasts.isNotEmpty
          ? g.scoreboardBroadcasts
          : [
              for (final name in g.broadcasts)
                SportsBroadcast(name, source: 'ESPN')
            ];
      // ESPN lists a game's primary carrier first. Score by that order so a
      // secondary or geo listing cannot win an alphabetical tie ("ABC" beating
      // the network that actually carries the game).
      for (final (position, listing) in scoreboard.indexed) {
        final network = listing.name;
        if (listing.isStreaming ||
            _streamingOnly.contains(network.toUpperCase())) {
          continue;
        }
        for (final i in _listedNetworkChannels(network)) {
          if (!_eligible(i, g) ||
              !_networkListingFits(i, listing.name, listing.country)) {
            continue;
          }
          final bias = _channelHints(i).bias;
          if (bias < 0) continue;
          // ESPN tennis broadcasters cover the tournament, not every court.
          add(
              i,
              g.league.kind == SportsKind.tennis
                  ? MatchReason.league
                  : MatchReason.network,
              250 - math.min(position, 8) * 8 + bias,
              network);
        }
      }
      // Event-specific web listings corroborate evidence, never override a
      // saved pick. Country must agree: rights differ between regional feeds.
      final localEvidence = Map<String, ChannelMatch>.of(found);
      for (final listing in g.onlineBroadcasts) {
        if (listing.isStreaming ||
            _streamingOnly.contains(listing.name.toUpperCase())) {
          continue;
        }
        if (listing.expiresAt != null && !now.isBefore(listing.expiresAt!)) {
          continue;
        }
        final scheduled = listing.programme;
        if (scheduled != null &&
            (scheduled.start.isAfter(reference) ||
                !scheduled.stop.isAfter(reference))) {
          continue;
        }
        var name = listing.name;
        if (listing.country.isNotEmpty) {
          name = name.replaceAll(
              RegExp(RegExp.escape(listing.country), caseSensitive: false), '');
        }
        for (final i in _listedNetworkChannels(name)) {
          if (!_eligible(i, g) ||
              !_networkListingFits(i, listing.name, listing.country)) {
            continue;
          }
          final channel = _channels[i];
          final old = localEvidence[channel.id];
          final previous = found[channel.id];
          if (old?.reason == MatchReason.pick) continue;
          final evidence =
              '${listing.name} · ${listing.source}${listing.country.isEmpty || listing.name.toLowerCase().contains(listing.country.toLowerCase()) ? '' : ' · ${listing.country}'}';
          final stronger = old != null &&
              (old.score >= 400 || (listing.tournamentOnly && old.isConfident));
          final candidate = ChannelMatch(
              channel,
              stronger
                  ? old.reason
                  : listing.requiresGuide
                      ? MatchReason.league
                      : listing.tournamentOnly
                          ? MatchReason.tournament
                          : MatchReason.listing,
              stronger
                  ? old.score + 25
                  : (listing.requiresGuide
                          ? 180
                          : listing.tournamentOnly
                              ? 330
                              : 360) +
                      _channelHints(i).bias,
              detail: stronger
                  ? old.detail
                  : listing.tournamentOnly
                      ? g.event?.title
                      : null,
              programme: old?.programme ?? scheduled,
              supportingBroadcasts: [evidence]);
          final winner = previous != null &&
                  (previous.isConfident && !candidate.isConfident ||
                      previous.isConfident == candidate.isConfident &&
                          previous.score > candidate.score)
              ? previous
              : candidate;
          found[channel.id] = ChannelMatch(channel, winner.reason, winner.score,
              detail: winner.detail,
              programme: winner.programme,
              supportingBroadcasts:
                  {...?previous?.supportingBroadcasts, evidence}.toList());
        }
      }
      // A dedicated full-coverage F1 broadcaster is useful during build-up,
      // even when its EPG only says "Live F1". Indexed lookup, never a playlist
      // scan per session. FAST channels and dated PPV placeholders do not qualify.
      if (isF1CoverageWindow(g, now)) {
        for (final i
            in candidates(const [' f1 ', ' formula 1 ', ' formula one '])) {
          if (!_eligible(i, g) || f1FeedKind(_channels[i]) != F1Feed.main) {
            continue;
          }
          final p = _epg.getCurrentProgram(_channels[i].epgId);
          if (p != null && p.isNowPlaying(reference)) {
            final text = _guideIdentity(p, _fixtureText(p.title));
            if (recorded(p) ||
                context.conflicts(g, text) ||
                f1ProgrammeConflicts(g, text) ||
                (!context.league.any(text.contains) &&
                    !context.event.any(text.contains))) {
              continue;
            }
          }
          add(i, MatchReason.network, 365 + _channelHints(i).bias,
              'Dedicated F1 coverage · scheduled session', p);
        }
      }
      // The same current slot shown by the guide UI is authoritative. Raw
      // query rows may overlap an older provider entry; use them only when the
      // current cache does not cover this fixture's reference time.
      found.removeWhere((_, match) {
        if (match.reason == MatchReason.pick) return false;
        // The programme's own feed grouping qualifies a compact code matchup
        // here too, or the pass would delete the match it just proved.
        final feedIndex = _byId[match.channel.id];
        final feedContext = feedIndex == null
            ? ''
            : '${sportsNormalize(_channels[feedIndex].group)} '
                '${_names[feedIndex]}';
        bool contradicts(EpgProgram p) {
          final title = (g.league.kind == SportsKind.team ||
                  g.league.kind == SportsKind.tennis ||
                  g.league.kind == SportsKind.racing)
              ? _guideIdentity(p, _fixtureText(p.title))
              : _fixtureText(p.title);
          return context.conflicts(g, title) ||
              f1ProgrammeConflicts(g, title) ||
              (g.state != GameState.post && recorded(p)) ||
              (_otherFixture(title) &&
                  !_opponentsFit(g, groups, title,
                      qualification: feedContext) &&
                  !_opponentsFit(g, _nameGroups(g, shortCodes: true), title,
                      qualification: feedContext, allowUnqualifiedCodes: true));
        }

        final programme = _epg.getCurrentProgram(match.channel.epgId);
        evidence(programme);
        final next = _epg.getNextProgram(match.channel.epgId);
        evidence(next);
        if (programme != null &&
            !programme.start.isAfter(reference) &&
            programme.stop.isAfter(reference)) {
          return contradicts(programme);
        }
        return (programmesByChannel[normalizeEpgId(match.channel.epgId)] ??
                const <EpgProgram>[])
            .any((p) =>
                !p.start.isAfter(reference) &&
                p.stop.isAfter(reference) &&
                contradicts(p));
      });
      // Auxiliary feeds are deliberately browsable but never replace the
      // main programme automatically. A saved camera choice remains a pick.
      for (final match in _guideMatches(g, picks)) {
        final previous = found[match.channel.id];
        if (previous == null || previous.score < match.score) {
          found[match.channel.id] = match;
        }
      }
      if (isFormulaOne(g)) {
        for (final m in found.values.toList()) {
          final role = f1FeedKind(m.channel);
          if (m.reason != MatchReason.pick &&
              role != null &&
              role != F1Feed.main &&
              role != F1Feed.other) {
            found[m.channel.id] = ChannelMatch(
                m.channel, MatchReason.league, math.min(m.score, 190),
                detail: f1FeedLabel(role),
                programme: m.programme,
                supportingBroadcasts: m.supportingBroadcasts);
          }
        }
      }
      finish();
    }
    if (indexVersion != _preparedFor) {
      return matchDay(allGames, picks,
          limit: limit,
          includeGuide: includeGuide,
          includePossible: includePossible,
          onProgress: onProgress,
          onStatus: onStatus);
    }
    publishProgress();
    final evidence = reads?.finish(
        usesSynopsis: games.any((g) => g.league.kind == SportsKind.team));
    for (final game in games) {
      final id = SportsChannelPicks.eventKey(game);
      final entryKey = '${includeGuide ? 'full' : 'quick'}:${eventKeys[id]}';
      _eventMatchCache[entryKey] = out[id]!;
      _eventMatchAge[entryKey] = now;
      final until = validUntil[id] ?? sportsMatchMemoryUntil(game, now);
      _eventMatchUntil[entryKey] = until;
      if (evidence != null) {
        _eventGuideEvidence[entryKey] = evidence;
      } else {
        _eventGuideEvidence.remove(entryKey);
      }
      if (disk != null) {
        disk.put(diskKey(game), _encodeStoredMatches(out[id]!), now, until);
      }
    }
    while (_eventMatchCache.length > 2048) {
      final oldest = _eventMatchCache.keys.first;
      _eventMatchCache.remove(oldest);
      _eventMatchAge.remove(oldest);
      _eventMatchUntil.remove(oldest);
      _eventGuideEvidence.remove(oldest);
    }
    if (disk != null) unawaited(disk.flush());
    progress.report(SportsWorkStage.verifying,
        completed: out.length, total: allGames.length);
    final resolved = _resolveFeedConflicts(out, allGames);
    _matchCache['${includeGuide ? 'full' : 'quick'}:$cacheKey'] =
        (resolved, now, batchExpiry());
    while (_matchCache.length > 8) {
      _matchCache.remove(_matchCache.keys.first);
    }
    // Reuse postings, not decisions. Exact row/tennis-context comparisons above
    // invalidate edits, including new synopsis evidence on another channel.
    if (!currentOnly && includeGuide && prepared.rows.length <= 160000) {
      _programmeIndexes.retain(prepared);
    }
    return resolved;
  }

  List<Map<String, dynamic>> _encodeStoredMatches(List<ChannelMatch> rows) => [
        for (final m in rows)
          {
            'id': m.channel.id,
            'reason': m.reason.name,
            'score': m.score,
            'detail': m.detail,
            'support': m.supportingBroadcasts,
            if (m.programme case final p?)
              'programme': {
                'id': p.channelId,
                'title': p.title,
                'description': p.description,
                'start': p.start.millisecondsSinceEpoch,
                'stop': p.stop.millisecondsSinceEpoch,
                'live': p.isLive,
              },
          }
      ];

  List<ChannelMatch>? _decodeStoredMatches(List<dynamic> rows) {
    try {
      final result = <ChannelMatch>[];
      for (final row in rows) {
        final channel = channelById(row['id'] as String);
        if (channel == null) return null;
        final p = row['programme'] as Map?;
        result.add(ChannelMatch(
            channel,
            MatchReason.values.byName(row['reason'] as String),
            row['score'] as int,
            detail: row['detail'] as String?,
            supportingBroadcasts: (row['support'] as List).cast<String>(),
            programme: p == null
                ? null
                : EpgProgram(
                    channelId: p['id'] as String,
                    title: p['title'] as String,
                    description: p['description'] as String?,
                    isLive: p['live'] == true,
                    start:
                        DateTime.fromMillisecondsSinceEpoch(p['start'] as int),
                    stop: DateTime.fromMillisecondsSinceEpoch(
                        p['stop'] as int))));
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  /// Downgrade confident matches when two live fixtures claim the same feed.
  /// Kept independent of the matcher index so the presentation session can
  /// apply the same rule when a name-first answer and a later guide answer
  /// arrive in separate batches.
  static int _compareMatches(ChannelMatch a, ChannelMatch b) {
    if (a.isConfident != b.isConfident) return a.isConfident ? -1 : 1;
    final rank = a.evidenceRank.compareTo(b.evidenceRank);
    if (rank != 0) return rank;
    final score = b.score.compareTo(a.score);
    if (score != 0) return score;
    final name = a.channel.name.compareTo(b.channel.name);
    return name != 0 ? name : a.channel.id.compareTo(b.channel.id);
  }

  static Map<String, List<ChannelMatch>> resolveSharedFeedConflicts(
      Map<String, List<ChannelMatch>> raw, Iterable<SportsGame> allGames) {
    if (raw.isEmpty) return raw;
    final live = allGames
        .where((g) => g.state == GameState.live && !g.league.isField)
        .toList();
    if (live.isEmpty) return raw;
    String feed(ChannelMatch m) => m.channel.epgId.isEmpty
        ? m.channel.id
        : normalizeEpgId(m.channel.epgId);
    final owners = <String, Map<String, int>>{};
    for (final g in live) {
      final id = SportsChannelPicks.eventKey(g);
      for (final m in raw[id] ?? const <ChannelMatch>[]) {
        if (!m.isConfident || m.reason == MatchReason.pick) continue;
        final evidence =
            (m.reason == MatchReason.guide || m.reason == MatchReason.name)
                ? 2
                : 1;
        final events = owners[feed(m)] ??= {};
        events[id] = math.max(events[id] ?? 0, evidence);
      }
    }
    final disputed = <String, String?>{};
    for (final entry in owners.entries) {
      if (entry.value.length < 2) continue;
      final exact = entry.value.entries.where((e) => e.value == 2).toList();
      // A unique explicit event/guide match beats weaker network listings.
      // Equally specific conflicting assignments remain uncertain.
      disputed[entry.key] = exact.length == 1 ? exact.single.key : null;
    }
    if (disputed.isEmpty) return raw;
    final out = Map<String, List<ChannelMatch>>.of(raw);
    for (final g in live) {
      final id = SportsChannelPicks.eventKey(g);
      final rows = raw[id];
      if (rows == null ||
          !rows.any((m) =>
              m.reason != MatchReason.pick &&
              m.isConfident &&
              disputed.containsKey(feed(m)) &&
              disputed[feed(m)] != id)) {
        continue;
      }
      final downgraded = [
        for (final m in rows)
          if (m.reason != MatchReason.pick &&
              m.isConfident &&
              disputed.containsKey(feed(m)) &&
              disputed[feed(m)] != id)
            ChannelMatch(
                m.channel,
                g.league.kind == SportsKind.team
                    ? MatchReason.league
                    : MatchReason.tournament,
                math.min(m.score, 300),
                detail: 'Shared feed · match uncertain',
                programme: m.programme,
                supportingBroadcasts: m.supportingBroadcasts)
          else
            m,
      ]..sort(_compareMatches);
      out[id] = downgraded;
    }
    return out;
  }

  Map<String, List<ChannelMatch>> _resolveFeedConflicts(
      Map<String, List<ChannelMatch>> raw, List<SportsGame> allGames) {
    final resolved = SportsChannelMatcher.resolveSharedFeedConflicts(
        raw, allGames);
    if (identical(resolved, raw)) return raw;
    return {
      for (final entry in resolved.entries)
        entry.key: _rankMatches(entry.value),
    };
  }

  List<ChannelMatch> _rankMatches(Iterable<ChannelMatch> matches) {
    final sorted = matches.toList()..sort(_compareMatches);
    // Diversify only ties. A weaker feed must never jump ahead of stronger
    // event/guide evidence merely because the better feed has HD variants.
    final list = <ChannelMatch>[];
    for (var start = 0; start < sorted.length;) {
      var end = start + 1;
      while (end < sorted.length &&
          sorted[end].score == sorted[start].score &&
          sorted[end].evidenceRank == sorted[start].evidenceRank &&
          sorted[end].isConfident == sorted[start].isConfident) {
        end++;
      }
      final seen = <String>{};
      final duplicates = <ChannelMatch>[];
      for (final match in sorted.sublist(start, end)) {
        if (seen.add(_channelHints(_byId[match.channel.id]!).canonical)) {
          list.add(match);
        } else {
          duplicates.add(match);
        }
      }
      list.addAll(duplicates);
      start = end;
    }
    return list;
  }

  /// Picker-only discovery. Never used to select a channel automatically or
  /// to admit events to "With channel". All relevant live-channel entries are
  /// returned; the event grid deliberately keeps its small, verified shortlist.
  Future<List<ChannelMatch>> alternativesFor(SportsGame game,
      {List<ChannelMatch> matches = const [],
      bool Function()? isCancelled}) async {
    await _prepareQueue;
    if (game.isGuideEvent) {
      return _rankMatches({
        for (final match in _guideMatches(game, _WorkerPicks(const {})))
          match.channel.id: match,
        for (final match in matches.where((m) => m.reason == MatchReason.pick))
          match.channel.id: match,
      }.values);
    }
    final now = _clock(), version = _preparedFor;
    final terms = _MatchTerms(game, _knownTennisTerms.keys.toList());
    final sport = game.league.espnPath.split('/').first;
    final broadTerms = <String>{
      ...terms.sport,
      if (isFormulaOne(game)) ...[' f1 ', ' formula 1 ', ' formula one '],
      if (sport == 'tennis') ...[
        ' atp ',
        ' wta ',
        ' itf ',
        ' utr ',
        ' tenis ',
        ' tenisz ',
        ' tennischannel '
      ],
    };
    bool related(String text) {
      if (sport == 'tennis' &&
          (text.contains(' table tennis ') || text.contains(' ping pong '))) {
        return false;
      }
      if (sport == 'soccer' &&
          (text.contains(' american football ') ||
              text.contains(' nfl ') ||
              text.contains(' college football '))) {
        return false;
      }
      return broadTerms.any(text.contains);
    }

    final guideText = <String,
        ({
      EpgProgram? current,
      String text,
      EpgProgram? next,
      String nextText
    })>{};
    DateTime until = now.add(const Duration(minutes: 1));
    ({EpgProgram? current, String text, EpgProgram? next, String nextText})
        slots(String id) {
      final saved = guideText[id];
      if (saved != null) return saved;
      final a = _epg.getCurrentProgram(id), b = _epg.getNextProgram(id);
      final current = a?.isNowPlaying(now) == true ? a : null;
      final next =
          b != null && b.start.isAfter(now) && b.stop.isAfter(now) ? b : null;
      for (final boundary in [current?.stop, next?.start]) {
        if (boundary != null && boundary.isBefore(until)) until = boundary;
      }
      final row = (
        current: current,
        text: current == null
            ? ''
            : '${_fixtureText(current.title)}${_fixtureText(_guideDescription(current))}',
        next: next,
        nextText: next == null
            ? ''
            : '${_fixtureText(next.title)}${_fixtureText(_guideDescription(next))}'
      );
      // Keep no per-channel empty entries for an 80k playlist with sparse EPG.
      if (current != null || next != null) guideText[id] = row;
      return row;
    }

    final key =
        '$version|${_epg.changeRevision}|${_epg.lastUpdated}|$sport|${isFormulaOne(game)}';
    final cached = _relatedCache[key];
    List<int> candidates;
    final slice = Stopwatch()..start();
    if (cached != null && now.isBefore(cached.$2)) {
      candidates = cached.$1;
    } else {
      candidates = [];
      final groups = <String, bool>{};
      for (var i = 0; i < _channels.length; i++) {
        if (i % 64 == 0 && slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          if (isCancelled?.call() == true) return const [];
          if (version != _preparedFor) {
            return alternativesFor(game,
                matches: matches, isCancelled: isCancelled);
          }
          slice.reset();
        }
        if (_excluded.contains(i)) continue;
        final c = _channels[i];
        final p = slots(c.epgId);
        if (related(_names[i]) ||
            groups.putIfAbsent(c.group, () => related(_fixtureText(c.group))) ||
            related(p.text) ||
            related(p.nextText)) {
          candidates.add(i);
        }
      }
      _relatedCache[key] = (candidates, until);
      while (_relatedCache.length > 4) {
        _relatedCache.remove(_relatedCache.keys.first);
      }
    }
    // Also discover narrowly named event feeds even if they lack a sport tag.
    final broad = candidates.toSet();
    final slotGroups = _nameGroups(game, shortCodes: true);
    final selected = <int>{
      ...broad,
      ..._channelsNaming(
          [...terms.event, ...terms.league, ...slotGroups.expand((g) => g)])
    };
    final found = {
      for (final m in matches)
        if (_byId.containsKey(m.channel.id)) m.channel.id: m
    };
    for (final m in _guideMatches(game, _WorkerPicks(const {}))) {
      final existing = found[m.channel.id];
      if (existing == null || existing.score < m.score) found[m.channel.id] = m;
    }
    final nameGroups = _nameGroups(game);
    for (final i in selected) {
      if (_excluded.contains(i)) continue;
      if (slice.elapsedMilliseconds >= _workSliceMs) {
        await Future<void>.delayed(Duration.zero);
        if (isCancelled?.call() == true) return const [];
        if (version != _preparedFor) {
          return alternativesFor(game,
              matches: matches, isCancelled: isCancelled);
        }
        slice.reset();
      }
      final c = _channels[i], p = slots(_channels[i].epgId);
      final name = _names[i];
      final currentRelated = related(p.text);
      final eventNow = terms.event.any(p.text.contains);
      final eventName = terms.event.any(name.contains);
      final namedEvent = slotGroups.isNotEmpty &&
          _opponentsFit(game, slotGroups, name, allowUnqualifiedCodes: true);
      if (!broad.contains(i) &&
          !eventName &&
          !namedEvent &&
          !terms.league.any(name.contains)) {
        continue;
      }
      // A feed's own grouping is league evidence for its compact titles:
      // "H01" under Hockey airing "7pm UTA @ MTL" is an NHL fixture.
      final feedQualification = '${sportsNormalize(c.group)} $name';
      final exactNow = p.current != null &&
          (sport == 'tennis'
              ? tennisProgrammeIsExact(game, p.current!)
              : nameGroups.isNotEmpty &&
                  _opponentsFit(game, nameGroups, p.text,
                      qualification: feedQualification));
      final programmeDate = p.current == null
          ? null
          : _dateInName(_fixtureText(p.current!.title));
      final datedProgramme =
          programmeDate != null && !_dateFitsEvent(programmeDate, game);
      final idleProgramme = _idleWords.hasMatch(p.text);
      final coverage = p.current == null
          ? null
          : terms.coverage(game, p.text,
              group: sportsNormalize(c.group),
              guide: true,
              persistent: true,
              allowTeamCoverage: true);
      final currentConflict = p.current != null &&
          (datedProgramme ||
              idleProgramme ||
              terms.conflicts(game, p.text) ||
              f1ProgrammeConflicts(game, p.text) ||
              _nonLiveCoverage(p.current!) ||
              (_otherFixture(p.text) &&
                  !_opponentsFit(game, nameGroups, p.text,
                      qualification: '${sportsNormalize(c.group)} $name')));
      final inactive = _idleWords.hasMatch(name);
      final dated = _dateInName(name);
      final staleName = dated != null && !_dateFitsEvent(dated, game);
      final bool eventCoverage =
          !currentConflict && (eventNow || eventName || namedEvent || exactNow);
      var score = !currentConflict && exactNow
          ? 390
          : !currentConflict && eventNow
              ? (coverage?.score ?? 280) + _channelHints(i).bias
              : !currentConflict && (namedEvent || eventName)
                  ? 250
                  : currentRelated && !currentConflict
                      ? 170
                      : currentRelated
                          ? 90
                          : related(name)
                              ? 65
                              : related(p.nextText)
                                  ? 40
                                  : 30;
      String detail = !currentConflict && exactNow
          ? 'Event evidence · additional suggestion'
          : eventCoverage
              ? 'Related event coverage'
              : currentRelated
                  ? 'Other coverage · check the current program'
                  : related(p.nextText)
                      ? 'Related program coming up'
                      : 'Sport-related channel · current match unverified';
      if (inactive ||
          idleProgramme ||
          datedProgramme ||
          (staleName && !currentRelated && !exactNow)) {
        score = 5;
        detail = inactive || idleProgramme
            ? 'Possibly inactive · check the channel listing'
            : datedProgramme
                ? 'Dated programme listing · current match unverified'
                : 'Dated channel listing · current match unverified';
      }
      final old = found[c.id];
      if (old == null || (!old.isConfident && score > old.score)) {
        found[c.id] = ChannelMatch(c,
            eventCoverage ? MatchReason.tournament : MatchReason.sport, score,
            detail: detail, programme: p.current ?? p.next);
      }
    }
    if (isCancelled?.call() == true) return const [];
    return _rankMatches(found.values);
  }

  /// Manual search uses only the loaded playlist and cached now/next guide.
  /// Work is time-sliced, cancellable and bounded to [limit] best results.
  Future<List<ChannelSearchResult>> searchWithGuide(String query,
      {List<ChannelMatch> matches = const [],
      int limit = 200,
      bool Function()? isCancelled}) async {
    await _prepareQueue;
    final normalized = _fixtureText(query).trim();
    if (normalized.isEmpty || limit <= 0) return const [];
    final version = _preparedFor;
    final now = DateTime.now();
    final cacheKey = jsonEncode([
      version,
      normalized,
      limit,
      _epg.changeRevision,
      now.millisecondsSinceEpoch ~/ 60000,
      for (final match in matches)
        [match.channel.id, match.score, match.reason.index]
    ]);
    final cached = _manualCache[cacheKey];
    if (cached != null) return cached;
    final words = normalized.split(' ').where((w) => w.isNotEmpty).toList();
    // One service-table lookup per search instead of one per channel: typing
    // "BTN" has to reach "Big Ten Network" and "ESPN 2" has to reach "ESPN2".
    final aliasKey = _networkKey(normalized);
    final aliasBucket = aliasKey.isEmpty
        ? const <int>{}
        : (_byCanonical[aliasKey]?.toSet() ?? const <int>{});
    final known = {for (final match in matches) match.channel.id: match};
    final guide = <String, List<({EpgProgram programme, String text})>>{};
    // Cached guide slots for one channel: a compact (programme, searchable
    // text) pair built once per search, so neither the typed words nor the
    // listing text are normalized per row.
    List<({EpgProgram programme, String text})> slotsFor(String epgId) {
      final cached = guide[epgId];
      if (cached != null) return cached;
      final current = _epg.getCurrentProgram(epgId);
      final next = _epg.getNextProgram(epgId);
      final slots = [
        for (final p in [current, next])
          if (p != null && p.stop.isAfter(now))
            (programme: p, text: _listingText(p))
      ];
      // Do not retain tens of thousands of empty guide entries on TV boxes.
      if (slots.isNotEmpty) guide[epgId] = slots;
      return slots;
    }

    // A listing is more than its title: providers name the network in the
    // synopsis ("Duke at North Carolina (CBSSN)") far more often than in the
    // title. The live guide's own search already reads title and description
    // together, which is why "CBSSN" finds the channel there; the picker read
    // titles only, so the same query found nothing.
    ({EpgProgram programme, String text})? matchedSlot(
            List<({EpgProgram programme, String text})> slots, String name) =>
        slots
            .where((p) =>
                words.any(p.text.contains) &&
                words.every((w) => name.contains(w) || p.text.contains(w)))
            .firstOrNull;

    // The main guide search reaches later listings; the picker must too. A
    // typed team usually plays tonight, when it is on neither the current
    // nor the next slot yet. One cached day-window title fetch covers the
    // whole search; short prefixes keep the now/next-only behavior rather
    // than scanning the title dictionary per keystroke.
    bool dayHit(String text, String name) =>
        words.any(text.contains) &&
        words.every((w) => name.contains(w) || text.contains(w));
    // The day-window read runs only as a fallback when names and now/next
    // slots find nothing at all (populated below), so ordinary searches
    // never touch the guide store; short prefixes keep the now/next-only
    // behavior rather than scanning the title dictionary per keystroke.
    var dayBest = const <int, EpgProgram>{};
    var scannedAny = false;
    // Null = proceed to (re)scan; non-null is terminal (cancelled or the
    // index moved and the whole search restarts).
    Future<List<ChannelSearchResult>?> fetchDayBest() async {
      final dayStart = DateTime(now.year, now.month, now.day);
      final List<EpgProgram> dayRows;
      try {
        dayRows = await _guideHits(
            dayStart, dayStart.add(const Duration(days: 2)), words.toSet());
      } catch (_) {
        // The day window is an optional extra: names and the now/next slots
        // have already produced what they can, so a failed guide-store read
        // must not turn a working search into "Search unavailable".
        return null;
      }
      if (isCancelled?.call() == true) return const [];
      if (version != _preparedFor) {
        return searchWithGuide(query,
            matches: matches, limit: limit, isCancelled: isCancelled);
      }
      final best = <int, EpgProgram>{};
      for (var r = 0; r < dayRows.length; r++) {
        if (r % 200 == 0) await Future<void>.delayed(Duration.zero);
        final p = dayRows[r];
        for (final i
            in _byEpgId[normalizeEpgId(p.channelId)] ?? const <int>[]) {
          if (_excluded.contains(i)) continue;
          if (!dayHit(_listingText(p), _names[i])) continue;
          final had = best[i];
          if (had == null) {
            best[i] = p;
            continue;
          }
          final liveNow = !p.start.isAfter(now) && p.stop.isAfter(now);
          final hadLiveNow = !had.start.isAfter(now) && had.stop.isAfter(now);
          if ((liveNow && !hadLiveNow) ||
              (liveNow == hadLiveNow && p.start.isBefore(had.start))) {
            best[i] = p;
          }
        }
      }
      dayBest = best;
      return null;
    }

    // restart=true asks the caller to rerun the whole search on the new
    // index. scannedAny records a non-seeded hit, which skips the fallback.
    Future<({List<ChannelSearchResult> results, bool restart})> scan() async {
      // [rank] orders the two things a result can be. 4 = the viewer picked
      // it for this event, 3 = the card's confident match, 2 = it answers the
      // typed words, 1 = the card's weak guess. Seeding alone used to outrank
      // everything, so searching the network a card named showed an unrelated
      // programme that merely mentioned the sport above the service itself;
      // a weak guess now sits below anything the query actually found, while a
      // pick or a confident match still leads (a typed team name is often
      // absent from the name of the channel that carries its game).
      final found = <
          ({
            ChannelSearchResult result,
            int score,
            int index,
            int rank
          })>[];
      // The event's own channels are what the viewer is usually looking for, so
      // they belong at the top even when the typed words are team names that the
      // channel name does not contain ("ACC Network" for a Duke game). They can
      // still be a programme hit in their own right: a query matching their
      // guide slot is labelled as one, not silently downgraded to a name match.
      final seeded = <String>{};
      for (final match in matches) {
        final index = _byId[match.channel.id];
        if (index == null || _excluded.contains(index)) continue;
        seeded.add(match.channel.id);
        final slot = matchedSlot(slotsFor(match.channel.epgId), _names[index]);
        final name = _names[index];
        final answers = slot != null ||
            words.every(name.contains) ||
            aliasBucket.contains(index);
        found.add((
          result: ChannelSearchResult(match.channel,
              match: match,
              programme: slot?.programme ?? match.programme,
              programmeSearchHit: slot != null),
          score: 3200 + match.score,
          index: index,
          rank: match.reason == MatchReason.pick
              ? 4
              : match.isConfident
                  ? 3
                  : answers
                      ? 2
                      : 1
        ));
      }
      int compare(
          ({
            ChannelSearchResult result,
            int score,
            int index,
            int rank
          }) a,
          ({
            ChannelSearchResult result,
            int score,
            int index,
            int rank
          }) b) {
        if (a.rank != b.rank) return b.rank.compareTo(a.rank);
        int evidenceTier(ChannelMatch? match) => match == null
            ? 0
            : match.reason == MatchReason.pick
                ? 3
                : match.isConfident
                    ? 2
                    : 1;
        final evidence = evidenceTier(b.result.match)
            .compareTo(evidenceTier(a.result.match));
        if (evidence != 0) return evidence;
        final score = b.score.compareTo(a.score);
        return score != 0 ? score : a.index.compareTo(b.index);
      }

      final slice = Stopwatch()..start();
      for (var i = 0; i < _channels.length; i++) {
        if (i % 32 == 0 && slice.elapsedMilliseconds >= _workSliceMs) {
          await Future<void>.delayed(Duration.zero);
          if (isCancelled?.call() == true) {
            return (results: const <ChannelSearchResult>[], restart: false);
          }
          if (version != _preparedFor) {
            return (results: const <ChannelSearchResult>[], restart: true);
          }
          slice.reset();
        }
        if (_excluded.contains(i)) continue;
        final channel = _channels[i];
        if (seeded.contains(channel.id)) continue;
        final name = _names[i];
        final nameHit = words.every(name.contains) || aliasBucket.contains(i);
        final slot = matchedSlot(slotsFor(channel.epgId), name);
        final day = dayBest[i];
        if (!nameHit && slot == null && day == null) continue;
        final match = known[channel.id];
        final score = (match == null ? 0 : 2000 + match.score) +
            (slot == null
                ? (day == null ? 0 : 40)
                : slot.programme.isNowPlaying(now)
                    ? 160
                    : 80) +
            (name.trim() == normalized
                ? 120
                : name.contains(' $normalized ')
                    ? 60
                    : 0);
        found.add((
          result: ChannelSearchResult(channel,
              match: match,
              programme: slot?.programme ?? day ?? match?.programme,
              programmeSearchHit: slot != null || day != null),
          score: score,
          index: i,
          rank: match == null
              ? 2
              : match.reason == MatchReason.pick
                  ? 4
                  : match.isConfident
                      ? 3
                      : 2
        ));
        scannedAny = true;
        if (found.length >= limit * 2) {
          found.sort(compare);
          found.removeRange(limit, found.length);
        }
      }
      if (isCancelled?.call() == true) {
        return (results: const <ChannelSearchResult>[], restart: false);
      }
      found.sort(compare);
      return (
        results: found.take(limit).map((r) => r.result).toList(),
        restart: false
      );
    }

    List<ChannelSearchResult> finish(List<ChannelSearchResult> results) {
      _manualCache[cacheKey] = results;
      while (_manualCache.length > 12) {
        _manualCache.remove(_manualCache.keys.first);
      }
      return results;
    }

    var scanned = await scan();
    if (scanned.restart) {
      return searchWithGuide(query,
          matches: matches, limit: limit, isCancelled: isCancelled);
    }
    if (!scannedAny && words.every((w) => w.length >= 3)) {
      final fetched = await fetchDayBest();
      if (fetched != null) return fetched;
      scanned = await scan();
      if (scanned.restart) {
        return searchWithGuide(query,
            matches: matches, limit: limit, isCancelled: isCancelled);
      }
    }
    return finish(scanned.results);
  }

  /// Channels whose name contains every word of [query] — the manual
  /// "Pick channel" search. Empty query = nothing.
  List<Channel> search(String query, {int limit = 200}) {
    final key = '${_fixtureText(query)}|$limit';
    final cached = _searchCache[key];
    if (cached != null) return cached;
    final words = _fixtureText(query)
        .trim()
        .split(' ')
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return const [];
    final out = <Channel>[];
    for (var i = 0; i < _names.length && out.length < limit; i++) {
      if (_excluded.contains(i)) continue;
      final n = _names[i];
      if (words.every((w) => n.contains(w))) out.add(_channels[i]);
    }
    // The same service under its other spelling: "BTN" finds "Big Ten
    // Network" and the reverse, through the canonical bucket rather than a
    // second prefix scan.
    final seen = {for (final channel in out) channel.id};
    for (final i in _byCanonical[_networkKey(query.trim())] ?? const <int>[]) {
      if (out.length >= limit) break;
      if (_excluded.contains(i) || !seen.add(_channels[i].id)) continue;
      out.add(_channels[i]);
    }
    _searchCache[key] = out;
    if (_searchCache.length > 24) _searchCache.remove(_searchCache.keys.first);
    return out;
  }
}

// Metadata below is derived only from the already-loaded scoreboard/playlist.
// No stream probing, provider calls, broadcast-rights service or extra API calls.
final _formatMarkers = RegExp(
    r'\b(?:2160|1080|720|576|480)[pi]\d*\b|\b[48]k\b|\b\d{2,3}fps\b',
    caseSensitive: false);
final _networkNumber = RegExp(
    r'\b((?:fox sports|f[ -]?sports|fs)\s+|(?:espn|tsn|sportsnet|bein sports)\s*)(\d+)\b',
    caseSensitive: false);
// Bally Sports became FanDuel Sports Network in 2024. Providers moved at
// different speeds, so a channel and a listing can name the same RSN by either
// brand. Collapse the brand and the "network" suffix on both sides.
final _rsnRename =
    RegExp(r'\b(?:bally|fanduel) sports(?: network)?\b', caseSensitive: false);

/// The channel name with quality labels, the RSN brand and a numbered
/// family's spelling folded onto one token, but before the service table.
String _networkBase(String name) => canonicalChannelKey(name
        .replaceAll(_formatMarkers, '')
        .replaceAll(_rsnRename, 'fanduel sports')
        .replaceAllMapped(_networkNumber, (m) {
      // "F-Sports 1", "F Sports 1" and "Fox Sports 1" are one service spelled
      // three ways. Collapse the spelling and number onto one token so every
      // variant produces the same canonical key.
      final family = m[1]!.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
      return switch (family) {
        'fs' || 'fsports' || 'foxsports' => 'foxsports${m[2]}',
        _ => '$family${m[2]}',
      };
    }));

/// One key per service, whichever way a provider spells it.
String _networkKey(String name) {
  final base = _networkBase(name);
  return _networkAliases[base] ?? base;
}

/// Every spelling of one linear service: the first entry is the identity the
/// rest collapse onto. A row is only ever compared, never displayed, so adding
/// a provider's wording cannot change what the viewer sees.
const _serviceSpellings = <List<String>>[
  ['ACCN', 'ACC Network'],
  ['SECN', 'SEC Network'],
  ['CBSSN', 'CBS Sports Network', 'CBS SN'],
  ['BTN', 'Big Ten Network', 'BIG 10 NETWORK'],
  ['BTN Alt', 'Big Ten Network Alternate'],
  ['FS1', 'Fox Sports 1', 'F-Sports 1', 'F Sports 1'],
  ['FS2', 'Fox Sports 2', 'F-Sports 2', 'F Sports 2'],
  ['ESPNU', 'ESPN U'],
  ['ESPNEWS', 'ESPN News'],
  ['NFLN', 'NFL Network', 'NFL Net'],
  // The service is sold as "NFL RedZone", but playlists write the bare name,
  // with or without the space, so all four spellings have to reach one bucket.
  ['NFL RedZone', 'NFL Red Zone', 'RedZone', 'Red Zone'],
  ['NBATV', 'NBA TV', 'NBA-TV'],
  ['MLBN', 'MLB Network', 'MLB Net'],
  ['NHLN', 'NHL Network', 'NHL Net'],
  ['Golf Channel', 'Golf Chnl'],
  ['USA Network', 'USA Net'],
  ['LHN', 'Longhorn Network'],
  ['P12N', 'Pac-12 Network', 'Pac 12 Network'],
  ['Tennis Channel', 'Tennis Chnl'],
  ['SNO', 'Sportsnet Ontario'],
  ['SNE', 'Sportsnet East'],
  ['SNP', 'Sportsnet Pacific'],
  ['SNW', 'Sportsnet West'],
  ['SN1', 'Sportsnet One', 'SPORTSNET1'],
  ['SN360', 'Sportsnet360'],
  ['NESN', 'NESN Boston'],
  ['TVA Sports', 'TVAS'],
  ['TVA Sports 2', 'TVAS2'],
];

final _networkAliases = _buildNetworkAliases();
Map<String, String> _buildNetworkAliases() {
  final result = <String, String>{};
  for (final spellings in _serviceSpellings) {
    final key = _networkBase(spellings.first);
    for (final spelling in spellings) {
      result[_networkBase(spelling)] = key;
    }
  }
  return result;
}

class _ChannelHints {
  _ChannelHints(
      this.group, this.date, this.bias, this.persistent, this.canonical);
  final String group, canonical;
  final ({int? year, int month, int day, bool ambiguous})? date;
  final int bias;
  final bool persistent;
}

// A numbered card identifies the whole broadcast, including its prelims;
// requiring the headline fighters alone misses guides such as "UFC 333".
String? _numberedFightCard(String text) {
  final id = combatCardIdentity(text);
  return id == null ? null : ' $id ';
}

final _fixtureSeparator = RegExp(r' (?:vs|v|versus|at) ');
final _tennisPair = RegExp(
    r' (?:vs|v|versus|against|faces|meets|plays|takes on|taking on|take on|head to head with) ');
final _tennisDashPair = RegExp(r' ~ ');
final _fixtureStructure = RegExp(r' [|~] ');
final _multiTennis = RegExp(
    r' (?:followed by|also featuring|also in action|matches include|line up|lineup|plus|later today|later on|and then) ');
final _tennisCourtBrand = RegExp(r'^ (?:centre|center) court ');
final _coverageOpponent = RegExp(
    r' (?:vs|v|versus) (?:day|early round|round|coverage|semifinals?|finals?|court|session|qualifying) ');
final _replayWords = RegExp(
    r' (?:replays?|repeat|re air(?:s)?|reairs?|rebroadcast|highlights?|hlts|hls|h l|condensed|recap|roundup|round up|classic|interviews?|news|movie|film|documentary|magazine|best of|top \d+|shots of) ');
// Guide titles can name the exact opponents while the synopsis reveals
// highlights or a repeat. Only introductory coverage copy is evidence;
// mentioning a previous meeting later in a live description is not.
final _nonLiveIntro = RegExp(
    r'^(?:(?:watch|a|the|full|extended|match|game|race|event) )*(?:highlights?|replay|repeat|rebroadcast|re air|condensed|documentary|movie|film|news|interview)\b|^(?:another chance to (?:watch|see)|relive)\b');
final _recordedRaceSession = RegExp(
    r'^[^.]{0,100}\b(?:race|practice|qualifying|shootout)\s+(?:\d+\s+)?(?:replay|repeat|highlights)\b',
    caseSensitive: false);
final _nonLiveCoverageCache = _SportsTextCache<(String, String), bool>();
bool _nonLiveCoverage(EpgProgram programme) {
  final description = _guideDescription(programme);
  final key = (programme.title, description);
  final cached = _nonLiveCoverageCache[key];
  if (cached != null) return cached;
  final title = _fixtureText(programme.title);
  final result = _unavailableGuide.hasMatch(title) ||
      _nonEventGuide.hasMatch(title) ||
      _replayWords.hasMatch(title) ||
      _nonLiveIntro.hasMatch(_fixtureText(description).trim()) ||
      _recordedRaceSession.hasMatch(description);
  if (programme.title.length <= 1024) {
    _nonLiveCoverageCache.put(
        key, result, programme.title.length + description.length);
  }
  return result;
}

// Provider-generated two-hour slots are still labelled End/No event long
// after a broadcast. Their XMLTV time span alone never proves availability.
final _nonEventGuide = RegExp(
    r' (?:previews?|post ?game|post ?match|post ?race|press conference) ');
final _unavailableGuide = RegExp(
    r'^ (?:end|ended) | (?:offline|off air|no events?|no match|no game|to be announced|coming soon) ');

final _idleWords = RegExp(
    r' (?:offline|off air|no event|no events|tba|to be announced|coming soon) ');
final _placeholder = RegExp(r'^ (?:tennis|atp|wta|golf|nba|nhl|nfl) \d+ $');

bool _otherFixture(String title) =>
    _fixtureSeparator.hasMatch(title) && !_coverageOpponent.hasMatch(title);

bool _isCollege(SportsLeague league) =>
    league.id.contains('ncaa') || league.espnPath.contains('college');

// School identities, not mascot guesses. Aliases are only used for college
// events, and still require both opponents and compatible sport/division.
const _schoolAliasGroups = [
  ['app state', 'appalachian state'],
  ['southern miss', 'southern mississippi'],
  ['uconn', 'connecticut'],
  ['ole miss', 'mississippi'],
  ['umass', 'massachusetts'],
  ['fau', 'florida atlantic'],
  ['usf', 'south florida'],
  ['ucf', 'central florida'],
  ['lsu', 'louisiana state'],
  ['boston university', 'boston u'],
  ['unc greensboro', 'uncg'],
  ['unc wilmington', 'uncw'],
  ['uab', 'alabama birmingham', 'alabama at birmingham'],
  ['umbc', 'maryland baltimore county'],
  ['uic', 'illinois chicago'],
];
final _schoolAliases = <String, List<String>>{
  for (final group in _schoolAliasGroups)
    for (final name in group)
      ' $name ': [for (final alias in group) ' $alias '],
};
final _schoolPrefix = RegExp(
    r'(?: north| south| east| west| northern| southern| eastern| western| central| mount| saint| st| uc| cal) $');
final _schoolSuffix = RegExp(
    r'^ (?:state|st|tech|a m|oh|fl|ny|pa|united|city|greensboro|wilmington|(?:at )?birmingham|baltimore county|chicago) ');

// The feed may shorten "Argentina U17" to "Argentina". Age evidence must
// survive those aliases; otherwise different squads become the same fixture.
final _koreanNationalTeam = RegExp(
    r'^ (north korea|korea dpr|dpr korea|south korea|korea republic|republic of korea)( u ?\d{2})? $');
final _countryYouthSuffix = RegExp(r' (?:u ?|under ?)(?:1[0-9]|2[0-3])$');

/// Words that are part of a club's brand rather than its place ("Sporting
/// Kansas City", "Real Salt Lake", "FC Dallas", "St. Louis City SC"):
/// [SportsChannelMatcher.placePhrase] drops them from either end before
/// taking the place a provider's event label uses.
const _clubMarkers = {
  'sporting',
  'real',
  'inter',
  'club',
  'cd',
  'ca',
  'cf',
  'fc',
  'afc',
  'sc',
  'deportivo',
  'atletico',
  'ac',
  'as',
  'ss',
  'ssc'
};
final _soccerAge =
    RegExp(r' (?:u ?|under ?|sub ?|moins de |unter |до )(1[0-9]|2[0-3]) ');
final _soccerAges = Expando<int>();
int _soccerAgeGroup(SportsGame game) => _soccerAges[
    game] ??= int.tryParse(_soccerAge.firstMatch(sportsNormalize(
            '${game.league.name} ${game.home.name} ${game.away.name}'))?[1] ??
        '') ??
    0;

/// Channel labels may name both sides by code alone ("B01: 7pm ATL @ WAS"),
/// so [allowUnqualifiedCodes] accepts a code matchup that has the connector but
/// no competition word. Guide text leaves it off: a program title that only
/// mentions two codes stays ambiguous until the fixture provides the league —
/// [qualification] is that league evidence when it comes from the feed itself
/// (a channel grouped under "Hockey" airing "7pm UTA @ MTL").
bool _opponentsFit(SportsGame game, List<List<String>> groups, String text,
    {bool allowUnqualifiedCodes = false, String qualification = ''}) {
  if (groups.isEmpty || !groups.every((g) => g.any(text.contains))) {
    return false;
  }
  if (game.league.kind != SportsKind.team) return true;
  if (game.league.soccer) {
    final ownAge = _soccerAgeGroup(game);
    final listedAge = int.tryParse(_soccerAge.firstMatch(text)?[1] ?? '') ?? 0;
    if (ownAge != listedAge) return false;
    if (ownAge == 0 && text.contains(' youth ')) return false;
  }
  final college = _isCollege(game.league);
  if (!college) {
    // Short codes are useful only with an explicit matchup and competition.
    // A prose mention of BOS/TOR must not confirm a professional fixture.
    bool codeOnly(SportsTeam team, List<String> phrases) {
      final code = sportsNormalize(team.abbreviation);
      return code.trim().isNotEmpty &&
          text.contains(code) &&
          !phrases.any((p) => p != code && text.contains(p));
    }

    if (codeOnly(game.home, groups[0]) || codeOnly(game.away, groups[1])) {
      final competition = [
        game.league.name,
        game.league.shortName,
        ...game.league.seriesPhrases
      ].map(sportsNormalize).toList();
      bool namesLeague(String source) =>
          competition.any((p) => p.trim().length >= 3 && source.contains(p));
      // A feed grouped under the sport itself ("Hockey") is league evidence
      // for that sport's codes: college and pro codes are distinct enough.
      final sportKey = sportsNormalize(game.league.espnPath.split('/').first);
      final qualified = namesLeague(text) ||
          (qualification.isNotEmpty &&
              (namesLeague(qualification) ||
                  (sportKey.trim().length >= 4 &&
                      qualification.contains(sportKey))));
      if ((!allowUnqualifiedCodes && !qualified) ||
          !_teamSynopsisConnector.hasMatch(text)) {
        return false;
      }
    }
  }
  List<(int, int)> spans(List<String> phrases) {
    final result = <(int, int)>[];
    for (final phrase in phrases) {
      var from = 0;
      while (from < text.length) {
        final start = text.indexOf(phrase, from);
        if (start < 0) break;
        final end = start + phrase.length;
        from = start + 1;
        // ESPN shortens FC Tokyo to Tokyo. A different explicitly named club
        // must not satisfy that city alias (including translated guide names).
        if (game.league.soccer &&
            phrase == ' tokyo ' &&
            text.startsWith('verdy ', end)) {
          continue;
        }
        if (college &&
            (_schoolPrefix.hasMatch(text.substring(0, start + 1)) ||
                _schoolSuffix.hasMatch(text.substring(end - 1)))) {
          continue;
        }
        result.add((start + 1, end - 1));
      }
    }
    return result;
  }

  final first = spans(groups[0]), second = spans(groups[1]);
  // "Michigan State" cannot count as both Michigan and Michigan State.
  // A country/network label before a delimiter cannot supply the other side
  // of an explicit fixture in the following segment.
  return first.any((a) => second.any((b) {
        if (a.$2 > b.$1 && b.$2 > a.$1) return false;
        final between = a.$2 <= b.$1
            ? text.substring(a.$2, b.$1)
            : text.substring(b.$2, a.$1);
        return !between.contains('|');
      }));
}

final _explicitSports = RegExp(sportsExplicitSportPattern);
final _slotSportLabel =
    RegExp(r' (?:soccer|football|tennis|volleyball) ppv \d+ ');
String _guideDescription(EpgProgram programme) {
  final description = programme.description?.trim() ?? '';
  return description.substring(0, math.min(description.length, 640));
}

final _synopsisOtherTime = RegExp(
    r' (?:tomorrow|yesterday|last (?:week|month|season|year)|next (?:week|month|season|year)|previous meeting|highlights|replay) ');
const _fixtureConnectorPattern = sportsFixtureConnectorPattern;
final _teamSynopsisConnector = RegExp(_fixtureConnectorPattern);
final _guideSportContext = RegExp(
    r' (?:volleyball|basketball|nba|wnba|baseball|mlb|npb|kbo|softball|soccer|football|hockey|nhl|rugby|golf|nfl|ncaaf|premier league|laliga|la liga|uefa|ncaa|sportscene|scottish championship) ');

final _guideIdentityCache = _SportsTextCache<(String, String), String>();
String _guideIdentity(EpgProgram programme, String title) {
  if (_otherFixture(title)) return title;
  final description = _guideDescription(programme);
  final key = (title, description);
  final cached = _guideIdentityCache[key];
  if (cached != null) return cached;
  final result = _guideIdentityText(title, description);
  if (title.length <= 1024) {
    _guideIdentityCache.put(
        key, result, title.length + description.length + result.length);
  }
  return result;
}

final _synopsisCoverageTitle = RegExp(
    r' (?:tennis|atp|wta|supercars|supercar|motogp|moto gp|moto2|moto3|formula 1|formula one|formula e|nascar|indycar|wec|imsa|world superbike|worldsbk|motorsport|motor racing) ');
String _guideIdentityText(String title, String synopsis) {
  // Generic "College Soccer" titles often put the actual opponents in the
  // synopsis. Inspect only the already-retrieved, bounded text. An explicit
  // different fixture in the title always wins over incidental synopsis text.
  final coverageTitle = _synopsisCoverageTitle.hasMatch(title);
  if (!coverageTitle && !sportsSynopsisMayNameFixture(synopsis)) return title;
  final titleHasSport = coverageTitle || _guideSportContext.hasMatch(title);
  if (!titleHasSport && !sportsSynopsisMayNameSport(synopsis)) return title;
  final description = _fixtureText(synopsis.replaceAll('@', ' at '));
  // Bounded synopsis indexing happens once, not per match or database row.
  if (coverageTitle) {
    return '$title$description';
  }
  if (!titleHasSport && !_explicitSports.hasMatch(description)) {
    return title;
  }
  if (!_teamSynopsisConnector.hasMatch(description)) return title;
  return '$title$description';
}

final _women = RegExp(
    r' (?:women|womens|female|ladies|femenil|femenina|femenino)(?: s)? | (?:soccer|volleyball|basketball|tennis) w | w (?:soccer|volleyball|basketball|tennis) ');
final _men = RegExp(
    r' (?:men|mens|male)(?: s)? | (?:soccer|volleyball|basketball|tennis) m | m (?:soccer|volleyball|basketball|tennis) ');
final _hockeyGender = (
  men: RegExp(r' hockey m | m (?:ice |field )?hockey '),
  women: RegExp(r' hockey w | w (?:ice |field )?hockey '),
);
final _rugbyGender = (
  men: RegExp(r' rugby m | m rugby '),
  women: RegExp(r' rugby w | w rugby '),
);

// Event-independent text facts can be shared across fixtures. Keep decisions
// in _MatchTerms: the same title can fit one sport/gender and contradict another.
class _ConflictEvidence {
  _ConflictEvidence(String text)
      : eventText = text.replaceAll(_slotSportLabel, ' ');
  final String eventText;
  late final sports = _explicitSports
      .allMatches(eventText)
      .map((m) => switch (m[1]!) {
            'american football' ||
            'college football' ||
            'nfl' ||
            'ncaaf' =>
              'football',
            'nba' || 'wnba' => 'basketball',
            'mlb' || 'npb' || 'kbo' => 'baseball',
            'nhl' || 'ice hockey' => 'hockey',
            'field hockey' => 'field-hockey',
            'table tennis' => 'table-tennis',
            'atp' || 'wta' => 'tennis',
            final name => name,
          })
      .toSet();
  late final men = _men.hasMatch(eventText);
  late final women = _women.hasMatch(eventText);
}

final _conflictEvidenceCache = _SportsTextCache<String, _ConflictEvidence>();
_ConflictEvidence _conflictEvidence(String text) {
  final cached = _conflictEvidenceCache[text];
  if (cached != null) return cached;
  final result = _ConflictEvidence(text);
  if (text.length <= 2048) {
    // The sport names come from a fixed vocabulary. Allow for that set as well
    // as both strings; no guide, fixture or channel objects are retained here.
    _conflictEvidenceCache.put(
        text, result, text.length + result.eventText.length + 256);
  }
  return result;
}

class _MatchTerms {
  _MatchTerms(SportsGame game, [this.tennisTerms = const []])
      : _game = game,
        sport = _sportTerms(game.league).map(sportsNormalize).toList(),
        event = _eventTerms(game),
        league = {
          game.league.name,
          if (game.league.shortName.length >= 3) game.league.shortName,
          ...game.league.seriesPhrases,
        }.map(sportsNormalize).where((p) {
          final sport = _sportTerms(game.league);
          return !sport.any((s) =>
              p == sportsNormalize(s) || p == sportsNormalize('$s channel'));
        }).toList();
  final SportsGame _game;
  // One context belongs to one immutable fixture. Retrieval, title checks and
  // synopsis validation must share exactly the same opponent vocabulary.
  late final nameGroups = SportsChannelMatcher._nameGroups(_game);
  late final String? fightCard = _game.league.espnPath.startsWith('mma/')
      ? _numberedFightCard(sportsNormalize(_game.event?.title ?? ''))
      : null;
  late final RegExp? _synopsisPair = _buildSynopsisPair();
  RegExp? _buildSynopsisPair() {
    final groups = nameGroups;
    if (groups.length != 2 || groups.any((g) => g.isEmpty)) return null;
    String side(List<String> group) =>
        '(?:${group.map((p) => RegExp.escape(p.trim())).join('|')})';
    const separator = _fixtureConnectorPattern;
    return RegExp(' (?:${side(groups[0])}$separator${side(groups[1])}|'
        '${side(groups[1])}$separator${side(groups[0])}) ');
  }

  bool synopsisNamesFixture(String description) {
    final text = _fixtureText(description.replaceAll('@', ' at '));
    final pair = _synopsisPair?.firstMatch(text);
    if (pair == null ||
        _multiTennis.hasMatch(text) ||
        !_opponentsFit(_game, nameGroups, text)) {
      return false;
    }
    // A schedule preview or recap can mention today's opponents together.
    // Inspect nearby qualifiers, not unrelated history later in a synopsis.
    final local = text.substring(
        math.max(0, pair.start - 32), math.min(text.length, pair.end + 48));
    return !_synopsisOtherTime.hasMatch(local);
  }

  late final _sportKey = _game.league.espnPath.split('/').first;
  // Do not widen the hot gender expressions for every sport. These compact
  // labels need an extra check only in hockey and rugby fixture contexts.
  late final _compactGender = switch (_sportKey) {
    'hockey' || 'field-hockey' => _hockeyGender,
    'rugby' => _rugbyGender,
    _ => null,
  };
  late final _identity =
      sportsNormalize('${_game.league.id} ${_game.league.name}');
  late final _female = _women.hasMatch(_identity) ||
      _game.league.id == 'wnba' ||
      _game.league.id == 'golf.lpga' ||
      _game.league.id.contains('.w.') ||
      _game.league.id == 'tennis.wta';
  late final _male = (!_female &&
          (_game.league.kind == SportsKind.team ||
              _game.league.kind == SportsKind.golf)) ||
      _men.hasMatch(_identity) ||
      _game.league.id.contains('.m.') ||
      _game.league.id == 'tennis.atp';
  late final _ownCourt = _court(sportsNormalize(_game.event?.court ?? ''));
  late final _ownRound = _round(sportsNormalize(_game.event?.session ?? ''));
  late final _familyIdentity = sportsNormalize(
      '${_game.league.id} ${_game.league.name} ${_game.league.shortName}');
  final List<String> sport, event, league;
  final List<String> tennisTerms;
  List<String> get all => [...event, ...league, ...sport];

  static List<String> _sportTerms(SportsLeague league) =>
      switch (league.espnPath.split('/').first) {
        'tennis' => ['tennis'],
        'soccer' => ['soccer', 'football'],
        'football' => ['american football'],
        'basketball' => ['basketball'],
        'hockey' => ['hockey', 'ice hockey'],
        'field-hockey' => ['field hockey'],
        'baseball' => ['baseball'],
        'golf' => ['golf'],
        'mma' => ['mma', 'mixed martial arts'],
        'racing' => ['motorsport', 'motor racing'],
        'rugby' => ['rugby'],
        'australian-football' => ['aussie rules', 'australian football'],
        'volleyball' => ['volleyball'],
        'poker' => ['poker', 'pokergo', 'wsop', 'world poker tour'],
        'darts' => ['darts', 'pdc'],
        'esports' => [
            'esports',
            'e sports',
            'counter strike',
            'dota 2',
            'valorant',
            'league of legends'
          ],
        'action-sports' => [
            'x games',
            'dew tour',
            'skateboarding',
            'snowboarding',
            'bmx',
            'surfing'
          ],
        'billiards' => ['snooker', 'billiards', 'ultimate pool'],
        'bowling' => ['bowling'],
        'badminton' => ['badminton'],
        'table-tennis' => ['table tennis'],
        _ => [],
      };

  static const _generic = {
    'open',
    'masters',
    'championship',
    'championships',
    'world',
    'tour',
    'international',
    'tournament',
    'finals',
    'final',
    'tennis',
    'golf',
    'grand',
    'prix',
    'the',
    'atp',
    'wta',
    'pga',
    'lpga',
    'ladies',
    'women',
    'womens',
    'men',
    'mens',
    'female',
    'male',
    'round',
    'series',
    'bank',
    'group',
    'cup',
    'singles',
    'doubles',
    'qualifying',
  };
  static List<String> _eventTerms(SportsGame game) {
    final title = _fixtureText(game.event?.title ?? '')
        .replaceFirst(RegExp(r' (?:presented by|powered by) .*'), ' ');
    if (title.trim().length < 6) return [];
    final out = <String>{
      title,
      if (game.league.espnPath.startsWith('mma/'))
        if (_numberedFightCard(title) case final card?) card,
      for (final name in game.event?.matchingNames ?? const <String>[])
        if (_fixtureText(name).trim().length >= 4 &&
            !_generic.contains(_fixtureText(name).trim()))
          _fixtureText(name),
    };
    final words = title.trim().split(' ');
    // Sponsor-prefixed tournaments: "Rolex Shanghai Masters" ->
    // "Shanghai Masters" / "Shanghai". Short aliases require sport/league
    // context later, so "US Open" golf cannot become an ATP match.
    if (game.league.kind == SportsKind.tennis ||
        game.league.kind == SportsKind.golf) {
      if (words.length >= 2) {
        final lastTwo = words.sublist(words.length - 2);
        if (lastTwo.any(
            (w) => !_generic.contains(w) && !RegExp(r'^\d+$').hasMatch(w))) {
          out.add(' ${lastTwo.join(' ')} ');
        }
        if (_generic.contains(words.last)) {
          final core = words[words.length - 2];
          if (core.length >= 4 && !_generic.contains(core)) out.add(' $core ');
        }
      }
    }
    final venue = _fixtureText(game.event?.venue ?? '');
    if (venue.trim().length >= 8 && venue.trim().contains(' ')) out.add(venue);
    return out.toList();
  }

  static String? _court(String text) {
    final courts = <String>{};
    for (final match in _courtPattern.allMatches(text)) {
      final number = match[1] ?? match[2];
      courts.add(number == null ? 'centre' : 'court ${int.parse(number)}');
    }
    // A programme covering several courts cannot identify one match.
    return courts.length == 1 ? courts.single : null;
  }

  static final _courtPattern = RegExp(
      r'\b(?:court (?:no )?(\d{1,2})|no (\d{1,2}) court|(?:centre|center|central) court|court (?:central|centre|center))\b');

  static String? _round(String text) {
    if (RegExp(r' (?:quarterfinals?|quarter finals?|qf) ').hasMatch(text)) {
      return 'qf';
    }
    if (RegExp(r' (?:semifinals?|semi finals?|sf) ').hasMatch(text)) {
      return 'sf';
    }
    if (text.contains(' final ') && !text.contains(' finals ')) return 'final';
    return null;
  }

  static final _raceSessionWords = RegExp(
      r' (sprint (?:qualifying|qualification|shootout|shoot out)|top (?:ten|10) shootout|ttso|(?:free )?practice(?: ?[123])?|fp ?[123]|qualifying|qualification|sprint|race) ');
  static String? _raceSession(String text) {
    // The title precedes the synopsis. Its explicit session takes precedence
    // over boilerplate description text copied from an earlier session.
    final word = _raceSessionWords.firstMatch(text)?.group(1);
    if (word == null) return null;
    if (word.startsWith('sprint ')) return 'sprint qualifying';
    if (word.startsWith('top ') || word == 'ttso') return 'shootout';
    if (word.contains('practice') || word.startsWith('fp')) return 'practice';
    if (word.startsWith('qual')) return 'qualifying';
    return word;
  }

  static final _supercarsSupport = RegExp(
      r' (?:supports?|support races?|carrera cup|aussie racing cars|superutes) ');
  static final _f1Support = RegExp(
      r' (?:formula [23]|formula two|formula three|f[23]|f1 academy|porsche supercup) ');
  static final _namedRaceSeries = RegExp(
      r' (?:formula 1|formula one|formula 2|formula two|formula 3|formula three|f1|f2|f3|f1 academy|motogp|moto2|moto3|supercars|carrera cup|aussie racing cars|superutes|gt world challenge|igtc|dtm|super gt|worldsbk|worldssp|imsa|nascar|indycar|wec|elms) ');
  static final _raceNumber = RegExp(r' race (\d+) ');
  static final _practiceNumber = RegExp(r' (?:practice|fp) ?(\d+) ');
  late final _ownRaceNumber = _raceNumber
      .firstMatch(sportsNormalize(_game.event?.session ?? ''))
      ?.group(1);
  late final _ownPracticeNumber = _practiceNumber
      .firstMatch(sportsNormalize(_game.event?.session ?? ''))
      ?.group(1);
  late final _ownRaceSession =
      _raceSession(sportsNormalize(_game.event?.session ?? ''));
  late final _ownGolfRound =
      _golfRound(sportsNormalize(_game.event?.session ?? ''));
  static String? _golfRound(String text) =>
      RegExp(r' round ([1-4]) ').firstMatch(text)?[1];

  // Quality/regional copies repeat the same evidence. Conflict checks depend
  // only on this immutable event context and the text, not the channel/clock.
  // Keep a small per-event memo rather than re-running every sport expression.
  final _conflictCache = <String, bool>{};
  bool conflicts(SportsGame game, String text) {
    if (!identical(game, _game)) return _conflicts(game, text);
    final cached = _conflictCache[text];
    if (cached != null) return cached;
    final result = _conflicts(game, text);
    if (text.length <= 2048) {
      if (_conflictCache.length >= 256) {
        for (final key
            in _conflictCache.keys.take(64).toList(growable: false)) {
          _conflictCache.remove(key);
        }
      }
      _conflictCache[text] = result;
    }
    return result;
  }

  bool _conflicts(SportsGame game, String text) {
    if (fightCard != null) {
      final other = _numberedFightCard(text);
      if (other != null && other != fightCard) return true;
    }
    final sport = _sportKey;
    // Some providers append "US: SOCCER PPV 4" to every kind of event.
    // Treat the event's sport as evidence, not that routing-slot label.
    final evidence = _conflictEvidence(text);
    final eventText = evidence.eventText;
    final namedSports = evidence.sports;
    if (namedSports.isNotEmpty && !namedSports.contains(sport)) return true;
    if (sport == 'golf' &&
        game.league.id != 'golf.champions-tour' &&
        (eventText.contains(' pga tour champions ') ||
            eventText.contains(' champions tour '))) {
      return true;
    }
    if (game.league.kind == SportsKind.racing) {
      // Distinguish Le Mans cars/bikes/supports and other endurance series
      // before a shared venue can contribute matching evidence.
      final otherEndurance = enduranceSeriesPatterns.containsKey(game.league.id)
          ? enduranceLeagueId(eventText.replaceAll(_fixtureStructure, ' '), '')
          : null;
      if (otherEndurance != null &&
          otherEndurance != game.league.id &&
          enduranceSeriesPatterns.containsKey(game.league.id)) {
        // Spa 24h is legitimately both GTWC Europe and IGTC.
        if (!const {'racing.gtwc', 'racing.igtc'}
            .containsAll({game.league.id, otherEndurance})) {
          return true;
        }
      }
      // Shared weekend coverage is not evidence for the headline race.
      if (game.isScheduleOnly &&
          ((game.league.id == 'racing.supercars' &&
                  _supercarsSupport.hasMatch(eventText)) ||
              (game.league.id == 'racing.f1' &&
                  _f1Support.hasMatch(eventText)))) {
        return true;
      }
      // Calendar venues can host several series. A different named series or
      // session number must not become an exact match for the same circuit.
      if (game.isScheduleOnly) {
        final ownSeries = league.any(eventText.contains);
        if (!ownSeries && _namedRaceSeries.hasMatch(eventText)) return true;
      }
      final otherRace = _raceNumber.firstMatch(eventText)?.group(1);
      final otherPractice = _practiceNumber.firstMatch(eventText)?.group(1);
      if ((_ownRaceNumber != null &&
              otherRace != null &&
              _ownRaceNumber != otherRace) ||
          (_ownPracticeNumber != null &&
              otherPractice != null &&
              _ownPracticeNumber != otherPractice)) {
        return true;
      }
      final session = _raceSession(eventText);
      if (_ownRaceSession != null &&
          session != null &&
          session != _ownRaceSession) {
        return true;
      }
    }
    if (game.league.kind == SportsKind.golf) {
      final round = _golfRound(eventText);
      if (_ownGolfRound != null && round != null && round != _ownGolfRound) {
        return true;
      }
    }
    final female = _female, male = _male;
    if ((female && evidence.men && !evidence.women) ||
        (male && evidence.women && !evidence.men)) {
      return true;
    }
    final compactGender = _compactGender;
    if (compactGender != null &&
        ((female &&
                compactGender.men.hasMatch(eventText) &&
                !compactGender.women.hasMatch(eventText) &&
                !evidence.women) ||
            (male &&
                compactGender.women.hasMatch(eventText) &&
                !compactGender.men.hasMatch(eventText) &&
                !evidence.men))) {
      return true;
    }
    if (game.league.kind == SportsKind.tennis) {
      // Compare only identities supplied by this scoreboard batch. Mixed
      // tournament coverage is allowed when our tournament is also named.
      if (!event.any(text.contains) && tennisTerms.any(text.contains)) {
        return true;
      }
      final court = _ownCourt;
      final listedCourt = _court(text);
      if (court != null &&
          listedCourt != null &&
          !_tennisCourtBrand.hasMatch(text) &&
          court != listedCourt) {
        return true;
      }
      final round = _ownRound;
      final listedRound = _round(text);
      if (round != null && listedRound != null && round != listedRound) {
        return true;
      }
      if (text.contains(' doubles ') ||
          text.contains(' juniors ') ||
          text.contains(' junior ') ||
          text.contains(' qualifying ') ||
          text.contains(' challenger ') ||
          text.contains(' itf ') ||
          text.contains(' table tennis ') ||
          text.contains(' ping pong ') ||
          text.contains(' collegiate ') ||
          text.contains(' college ')) {
        return true;
      }
      if (game.league.id == 'tennis.atp' &&
          text.contains(' wta ') &&
          !text.contains(' atp ')) {
        return true;
      }
      if (game.league.id == 'tennis.wta' &&
          text.contains(' atp ') &&
          !text.contains(' wta ')) {
        return true;
      }
    }
    if (sport == 'soccer' &&
        (text.contains(' american football ') ||
            text.contains(' nfl ') ||
            text.contains(' college football '))) {
      return true;
    }
    const families = {
      'basketball': [
        'nba',
        'wnba',
        'nbl',
        'college basketball',
        'ncaa basketball'
      ],
      'hockey': ['nhl', 'college hockey'],
      'football': ['nfl', 'college football', 'ncaaf'],
      'baseball': ['mlb', 'college baseball'],
      'golf': ['pga', 'lpga', 'liv golf', 'dp world tour'],
    };
    final siblings = families[sport];
    if (siblings != null) {
      final own = _familyIdentity;
      final named = siblings.where((s) => text.contains(' $s ')).toList();
      if (named.isNotEmpty && !named.any((s) => own.contains(' $s '))) {
        return true;
      }
    }
    return false;
  }

  /// Score for a channel whose category itself names this fixture's league —
  /// or, only where the league opts into sport-only suggestions, its sport.
  /// Null when the category says nothing about this fixture.
  int? categoryScore(String group) {
    if (group.trim().isEmpty) return null;
    if (league.any(group.contains)) return 340;
    if (_game.league.allowSportOnlySuggestions && sport.any(group.contains)) {
      return 300;
    }
    return null;
  }

  /// Words that make a channel its league's own network instead of a feed for
  /// a single game: "NHL Network", "NBA TV", "NHL Center Ice".
  static const _brandWords = [
    'network',
    ' tv ',
    'television',
    ' channel ',
    'radio',
    'center ice',
    'centre ice',
  ];

  /// True when [text] names only this league (or sport) plus a broadcast brand.
  /// Such a channel carries the league's studio programming: it can never say
  /// which fixture is on, so it must not be confident evidence for a game.
  bool isLeagueBrand(String text) {
    final padded = ' ${text.trim()} ';
    if (padded.trim().isEmpty) return false;
    if (event.any(padded.contains)) return false;
    if (!league.any(padded.contains) && !sport.any(padded.contains)) {
      return false;
    }
    return _brandWords.any(padded.contains);
  }

  ({int score, MatchReason reason})? coverage(SportsGame game, String text,
      {String group = '',
      required bool guide,
      required bool persistent,
      bool allowTeamCoverage = false}) {
    // Routing labels such as "US: SOCCER PPV 8" also host tennis, gymnastics
    // and empty slots. They cannot supply sport evidence for a generic title.
    text = text.replaceAll(_slotSportLabel, ' ');
    if (conflicts(game, text) || _otherFixture(text)) return null;
    // A linear tennis/golf channel can cover an ongoing tournament. A team
    // sport channel alone cannot identify which of many simultaneous games
    // it is showing; do not present it as a matched event.
    if (game.league.kind == SportsKind.team && !allowTeamCoverage) return null;
    final byLeague = league.any(text.contains);
    final bySport = sport.any(text.contains);
    final context = byLeague || bySport || sport.any(group.contains);
    if (event.any((term) =>
        text.contains(term) &&
        ((game.isScheduleOnly ? byLeague : context) ||
            (!game.isScheduleOnly &&
                game.league.isField &&
                term.trim().contains(' '))))) {
      final ownCourt = _ownCourt;
      final ownRound = _ownRound;
      final tennis = game.league.kind == SportsKind.tennis;
      final mixedTennis = tennis &&
          (text.contains(' around the world ') ||
              _multiTennis.hasMatch(text) ||
              tennisTerms
                  .any((term) => !event.contains(term) && text.contains(term)));
      // "Center Court Live" is a program brand, not a court assignment.
      // A programme dedicated to this tournament is a better suggestion than
      // a round-up switching between several venues, even with the same round.
      final brandedCourt = _tennisCourtBrand.hasMatch(text);
      final detailBonus = game.league.kind == SportsKind.tennis
          ? (ownCourt != null &&
                      !mixedTennis &&
                      !brandedCourt &&
                      ownCourt == _court(text)
                  ? 20
                  : 0) +
              (ownRound != null && ownRound == _round(text) ? 8 : 0) -
              (mixedTennis ? 50 : 0)
          : 0;
      return (
        score: (guide ? 310 : 280) + detailBonus,
        reason: MatchReason.tournament
      );
    }
    if (guide || persistent) {
      if (byLeague) {
        // The league's own network is a last-resort suggestion, never a match
        // for the specific game it happens to be airing studio coverage of.
        if (isLeagueBrand(text)) {
          return (score: guide ? 90 : 60, reason: MatchReason.league);
        }
        return (score: guide ? 210 : 150, reason: MatchReason.league);
      }
      if (bySport && game.league.allowSportOnlySuggestions) {
        return (score: guide ? 120 : 80, reason: MatchReason.sport);
      }
    }
    return null;
  }
}

Set<int> _naming(
    List<String> phrases, List<String> texts, Map<String, List<int>> index) {
  final hits = <int>{};
  for (final phrase in phrases) {
    final words = phrase.trim().split(' ').where((w) => w.length >= 2);
    if (words.isEmpty) continue;
    List<int>? best;
    for (final word in words) {
      final list = index[word];
      if (list == null) {
        best = null;
        break;
      }
      if (best == null || list.length < best.length) best = list;
    }
    if (best == null) continue;
    for (final i in best) {
      if (texts[i].contains(phrase)) hits.add(i);
    }
  }
  return hits;
}

const _countryTags = {
  'united kingdom': ['uk', 'gb', 'british', 'united kingdom'],
  'united states': ['us', 'usa', 'united states'],
  'australia': ['au', 'aus', 'australia', 'australian'],
  'canada': ['ca', 'can', 'canada', 'canadian'],
  'france': ['fr', 'france', 'french'],
  'germany': ['de', 'germany', 'german'],
  'spain': ['es', 'spain', 'spanish'],
  'italy': ['it', 'italy', 'italian'],
  'new zealand': ['nz', 'new zealand'],
};

/// True when a channel name or group carries any recognisable region label.
bool _regionTagged(String name, String group) {
  final text = ' ${name.trim()} ${group.trim()} ';
  return _countryTags.values
      .any((tags) => tags.any((tag) => text.contains(' $tag ')));
}

/// Services whose shorthand names one home market. A listing without a country
/// ("FS1") is a US listing; a generic name such as "TNT" says nothing at all.
final _usServiceKeys = {
  for (final name in const [
    'ACCN',
    'SECN',
    'CBSSN',
    'BTN',
    'BTN Alt',
    'FS1',
    'FS2',
    'ESPNU',
    'ESPNEWS',
    'NFLN',
    'NFL RedZone',
    'NBATV',
    'MLBN',
    'NHLN',
    'Golf Channel',
    'USA Network',
    'LHN',
    'P12N',
    'Tennis Channel',
  ])
    _networkKey(name),
};
String _serviceCountry(String name) =>
    _usServiceKeys.contains(_networkKey(name)) ? 'United States' : '';

bool _listingCountryFits(String country, String name, String group) {
  if (country.isEmpty) return true;
  const tags = _countryTags;
  final normalizedCountry = sportsNormalize(country).trim();
  final expected = tags[normalizedCountry] ?? [normalizedCountry];
  for (final region in tags.entries) {
    if (region.key == normalizedCountry) continue;
    if (region.value.any((tag) => name.contains(' $tag '))) return false;
  }
  final text = ' $name $group ';
  return expected.any((tag) => text.contains(' $tag '));
}
