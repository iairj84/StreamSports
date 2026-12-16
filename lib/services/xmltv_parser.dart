import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../models/epg_program.dart';
import '../utils/channel_name_matching.dart';
import '../utils/constants.dart';
import '../utils/thai_epg.dart';
import 'epg_database.dart';

typedef XmltvResult = ({
  int stored,
  Map<String, String> channelNames,
  Map<String, EpgProgram> nowPlaying,
});

/// Decode and parse in a worker while retaining database ownership in the caller.
/// Pull-based input and acknowledged row batches bound memory even when the
/// download is fast or SQLite is busy. No complete XML document is buffered.
Future<XmltvResult> parseXmltvInBackground(
  Stream<List<int>> input, {
  Set<String>? knownChannelIds,
  Set<String>? knownChannelNames,
  String namespace = '',
  required String noTitle,
  DateTime? now,
  Duration timeout = const Duration(minutes: 10),
  required Future<void> Function(List<EpgRow>) onRows,
}) async {
  final messages = ReceivePort();
  final bytes = _XmltvInput(input);
  Isolate? worker;
  try {
    worker = await Isolate.spawn(
        _xmltvWorker,
        (
          port: messages.sendPort,
          knownChannelIds: knownChannelIds,
          knownChannelNames: knownChannelNames,
          namespace: namespace,
          noTitle: noTitle,
          now: now ?? DateTime.now(),
        ),
        onError: messages.sendPort,
        onExit: messages.sendPort,
        debugName: 'xmltv-parser');
    Future<XmltvResult> receive() async {
      await for (final message in messages) {
        switch (message) {
          case ('read', SendPort reply):
            reply.send(await bytes.read());
          case ('rows', List<EpgRow> rows, SendPort reply):
            await onRows(rows);
            reply.send(true);
          case ('done', XmltvResult result):
            return result;
          case ('error', String error, String stack):
            Error.throwWithStackTrace(
                FormatException(error), StackTrace.fromString(stack));
          case [String error, String stack]:
            Error.throwWithStackTrace(
                StateError(error), StackTrace.fromString(stack));
          default:
            throw StateError('XMLTV parser stopped before completing');
        }
      }
      throw StateError('XMLTV parser closed before completing');
    }

    return await receive().timeout(timeout);
  } finally {
    worker?.kill(priority: Isolate.immediate);
    messages.close();
    await bytes.cancel();
  }
}

// Bound each cross-isolate copy without an async-generator wrapper: cancelling
// a stalled download must cancel its subscription immediately, not wait for the
// generator's pending read. A slice owns its bytes (no full-file backing buffer).
class _XmltvInput {
  _XmltvInput(Stream<List<int>> input) : _iterator = StreamIterator(input);
  final StreamIterator<List<int>> _iterator;
  List<int> _chunk = const [];
  int _offset = 0;

  Future<List<int>?> read() async {
    while (_offset == _chunk.length) {
      if (!await _iterator.moveNext()) return null;
      _chunk = _iterator.current;
      _offset = 0;
    }
    final end = (_offset + 64 * 1024).clamp(0, _chunk.length);
    final result = _chunk.sublist(_offset, end);
    _offset = end;
    return result;
  }

  Future<void> cancel() => _iterator.cancel();
}

typedef _XmltvRequest = ({
  SendPort port,
  Set<String>? knownChannelIds,
  Set<String>? knownChannelNames,
  String namespace,
  String noTitle,
  DateTime now,
});

Future<Object?> _request(
    SendPort port, Object Function(SendPort) message) async {
  final reply = ReceivePort();
  try {
    port.send(message(reply.sendPort));
    return await reply.first;
  } finally {
    reply.close();
  }
}

void _xmltvWorker(_XmltvRequest request) async {
  Stream<List<int>> input() async* {
    while (true) {
      final bytes = await _request(request.port, (reply) => ('read', reply));
      if (bytes == null) return;
      yield bytes as List<int>;
    }
  }

  try {
    final result = await _parseXmltvStream(
      _autoGunzip(input()),
      knownChannelIds: request.knownChannelIds,
      knownChannelNames: request.knownChannelNames,
      namespace: request.namespace,
      noTitle: request.noTitle,
      now: request.now,
      onRows: (rows) async {
        await _request(request.port, (reply) => ('rows', rows, reply));
      },
    );
    // Transfer ownership of the final channel catalogues instead of copying
    // potentially thousands of currently-airing programmes back to the UI.
    Isolate.exit(request.port, ('done', result));
  } catch (error, stack) {
    Isolate.exit(request.port, ('error', error.toString(), stack.toString()));
  }
}

/// Sniff across chunk boundaries, including a one-byte first network packet.
Stream<List<int>> _autoGunzip(Stream<List<int>> input) async* {
  final it = StreamIterator(input);
  try {
    final prefix = <int>[];
    while (prefix.length < 2 && await it.moveNext()) {
      prefix.addAll(it.current);
    }
    if (prefix.isEmpty) return;
    Stream<List<int>> rebuilt() async* {
      yield prefix;
      while (await it.moveNext()) {
        yield it.current;
      }
    }

    final compressed =
        prefix.length >= 2 && prefix[0] == 0x1f && prefix[1] == 0x8b;
    yield* compressed ? rebuilt().transform(gzip.decoder) : rebuilt();
  } finally {
    await it.cancel();
  }
}

/// Parses XMLTV with a small hand-written streaming scanner rather than
/// building a full DOM or allocating an event object for every XML token —
/// full program guides (many channels x many days) are routinely well
/// over 100MB of XML, and loading that into one String plus a full
/// [XmlDocument] tree is exactly the kind of allocation that triggers an
/// OutOfMemoryError on a phone's capped per-app heap.
///
/// Programmes are handed to [onRows] in batches as they're parsed, never
/// accumulated — only those inside the stored window
/// ([AppConstants.epgPastRetention]/[AppConstants.epgFutureWindow]) and,
/// when [knownChannelIds] is non-null, only for channels in it (a shared
/// multi-provider source routinely covers far more channels than any
/// one playlist actually has).
Future<
    ({
      int stored,
      Map<String, String> channelNames,
      Map<String, EpgProgram> nowPlaying
    })> _parseXmltvStream(
  Stream<List<int>> byteStream, {
  Set<String>? knownChannelIds,
  Set<String>? knownChannelNames,
  String namespace = '',
  required DateTime now,
  required String noTitle,
  required Future<void> Function(List<EpgRow> rows) onRows,
}) async {
  const batchSize = 5000;
  var pending = <EpgRow>[];
  var stored = 0;
  // Every <channel id>'s first <display-name> — never filtered by
  // [knownChannelIds]: see [EpgService._channelCatalog]'s doc comment for
  // why the *whole* feed's directory matters here, not just whatever one
  // playlist already owns.
  final channelNames = <String, String>{};
  // Every <channel id>'s own currently-airing programme, same
  // unfiltered-by-design reasoning as [channelNames] — "Assign EPG
  // channel" needs to show what's actually on right now for each
  // *candidate* id, most of which aren't in [knownChannelIds] at all
  // (that's the whole point of searching for one). Bounded the same
  // way [channelNames] is (one entry per channel, not per programme),
  // so keeping it unfiltered costs nothing worth guarding against.
  final nowPlaying = <String, EpgProgram>{};
  // Feed ids kept only because their <display-name> matches a channel the
  // playlist owns. An extra guide normally publishes ids that differ from the
  // playlist's own tvg-ids, and without this its rows were stored for nobody.
  final namedIds = <String>{};
  // Cached for feeds that publish no <channel> directory at all: the id text
  // itself is then the only link to a playlist channel ("TSN1"), and a
  // programme may also arrive before its own <channel> entry.
  final idNamesChannel = <String, bool>{};
  final minStopMs =
      now.subtract(AppConstants.epgPastRetention).millisecondsSinceEpoch;
  final maxStartMs =
      now.add(AppConstants.epgFutureWindow).millisecondsSinceEpoch;

  String? channelId;
  String? startRaw;
  String? stopRaw;
  DateTime? programmeStart;
  DateTime? programmeStop;
  // Programmes that cannot be stored or shown as now playing do not need
  // their text parsed. Large feeds routinely contain many days of listings
  // outside the retained window; skipping those strings avoids building and
  // discarding megabytes of titles and descriptions while parsing.
  bool inProgramme = false;
  bool skipProgrammeBody = false;
  // 'title'/'desc'/'sub-title' while inside one of those, or 'display-name'
  // while inside a <channel> — safe to share one flag either way since XMLTV
  // never nests one inside the other.
  String? currentTextTag;
  String? title;
  String? desc;
  String? subtitle;
  var isLive = false;
  String? catalogChannelId;
  String? catalogDisplayName;
  final preferEnglish = namespace == thaiEpgPrefix;
  String? localizedText;
  var languagePriority = 0,
      titlePriority = -1,
      descPriority = -1,
      subtitlePriority = -1;

  void finalizeProgramme() {
    final id = channelId;
    final start = programmeStart;
    final stop = programmeStop;
    if (id == null || start == null || stop == null) return;
    try {
      final cleanTitle =
          title?.trim().isNotEmpty == true ? title!.trim() : noTitle;
      // Preserve episode/match subtitles in the existing searchable synopsis.
      // This needs no database migration and keeps the guide's show title intact.
      final cleanSubtitle = subtitle?.trim() ?? '';
      final description = desc?.trim() ?? '';
      var combined = description;
      if (cleanSubtitle.isNotEmpty) {
        final subtitleLower = cleanSubtitle.toLowerCase();
        if (!description.toLowerCase().contains(subtitleLower) &&
            !cleanTitle.toLowerCase().contains(subtitleLower)) {
          combined = '$cleanSubtitle\n$description'.trim();
        }
      }
      final cleanDesc = combined.isEmpty ? null : combined;
      if (!now.isBefore(start) && now.isBefore(stop)) {
        nowPlaying[id] = EpgProgram(
          channelId: id,
          title: cleanTitle,
          description: cleanDesc,
          isLive: isLive,
          start: start,
          stop: stop,
        );
      }
      if (knownChannelIds != null &&
          !knownChannelIds.contains(id) &&
          !namedIds.contains(id) &&
          !(idNamesChannel[id] ??=
              _idNamesPlaylistChannel(id, knownChannelNames))) {
        return;
      }
      final startMs = start.millisecondsSinceEpoch;
      final stopMs = stop.millisecondsSinceEpoch;
      if (stopMs <= minStopMs || startMs >= maxStartMs) return;
      pending.add((
        channelId: id,
        startMs: startMs,
        stopMs: stopMs,
        title: cleanTitle,
        description: cleanDesc,
        isLive: isLive,
      ));
    } catch (_) {
      // Unparseable timestamp — skip this one programme, keep going.
    }
  }

  Future<void> flush() async {
    if (pending.isEmpty) return;
    final rows = pending;
    pending = <EpgRow>[];
    stored += rows.length;
    await onRows(rows);
  }

  void handleStart(
      String name, bool selfClosing, Map<String, String> attrs) {
    if (name == 'programme') {
      inProgramme = true;
      channelId = null;
      startRaw = null;
      stopRaw = null;
      programmeStart = null;
      programmeStop = null;
      skipProgrammeBody = true;
      title = null;
      desc = null;
      subtitle = null;
      subtitlePriority = -1;
      titlePriority = -1;
      descPriority = -1;
      localizedText = null;
      isLive = false;
      currentTextTag = null;
      for (final entry in attrs.entries) {
        switch (entry.key) {
          case 'channel':
            channelId = '$namespace${entry.value.trim().toLowerCase()}';
          case 'start':
            startRaw = entry.value;
          case 'stop':
            stopRaw = entry.value;
        }
      }
      // Decide retention before handling text. Anything outside the stored
      // window cannot become a row or the current programme, so leave its
      // title and description unparsed. When no display-name linking is
      // possible, programmes for unknown channels need text only if they
      // are on now; their names are already known to be unlinked.
      if (channelId != null && startRaw != null && stopRaw != null) {
        try {
          final start = _parseXmltvTime(startRaw!);
          final stop = _parseXmltvTime(stopRaw!);
          programmeStart = start;
          programmeStop = stop;
          skipProgrammeBody = stop.millisecondsSinceEpoch <= minStopMs ||
              start.millisecondsSinceEpoch >= maxStartMs;
          if (!skipProgrammeBody &&
              knownChannelIds != null &&
              !knownChannelIds.contains(channelId) &&
              !namedIds.contains(channelId) &&
              (knownChannelNames == null || knownChannelNames.isEmpty)) {
            skipProgrammeBody =
                !(idNamesChannel[channelId!] ??=
                    _idNamesPlaylistChannel(channelId!, knownChannelNames)) &&
                (now.isBefore(start) || !now.isBefore(stop));
          }
        } catch (_) {
          programmeStart = null;
          programmeStop = null;
          skipProgrammeBody = true;
        }
      }
      // A self-closing <programme/> has no title/desc children and no
      // matching end tag, so it must be recorded right here.
      if (selfClosing && !skipProgrammeBody) finalizeProgramme();
      if (selfClosing) inProgramme = false;
    } else if (name == 'live') {
      if (!inProgramme || !skipProgrammeBody) isLive = true;
    } else if (name == 'channel') {
      inProgramme = false;
      catalogChannelId = null;
      catalogDisplayName = null;
      currentTextTag = null;
      for (final entry in attrs.entries) {
        if (entry.key == 'id') {
          catalogChannelId =
              '$namespace${entry.value.trim().toLowerCase()}';
        }
      }
    } else if ((name == 'title' ||
            name == 'desc' ||
            name == 'sub-title' ||
            name == 'display-name') &&
        !selfClosing &&
        (!inProgramme || !skipProgrammeBody)) {
      // Self-closing versions of these carry no text — leave
      // currentTextTag unset so we don't wait on an end tag that
      // will never arrive for them.
      if (name == 'display-name' && catalogDisplayName != null) return;
      currentTextTag = name;
      if (preferEnglish &&
          (name == 'title' || name == 'desc' || name == 'sub-title')) {
        localizedText = '';
        final lang = (attrs['lang'] ?? '').toLowerCase();
        languagePriority = lang == 'en' || lang.startsWith('en-') ? 2 : 0;
      }
    }
  }

  void handleText(String value) {
    if ((!inProgramme || !skipProgrammeBody) &&
        preferEnglish &&
        (currentTextTag == 'title' ||
            currentTextTag == 'desc' ||
            currentTextTag == 'sub-title')) {
      localizedText = (localizedText ?? '') + value;
    } else if ((!inProgramme || !skipProgrammeBody) &&
        currentTextTag == 'title') {
      title = (title ?? '') + value;
    } else if ((!inProgramme || !skipProgrammeBody) &&
        currentTextTag == 'sub-title') {
      subtitle = (subtitle ?? '') + value;
    } else if ((!inProgramme || !skipProgrammeBody) &&
        currentTextTag == 'desc') {
      desc = (desc ?? '') + value;
    } else if (currentTextTag == 'display-name') {
      // First <display-name> only — a channel can list several
      // (language variants, abbreviations); the first is XMLTV's own
      // convention for "the" name.
      catalogDisplayName = (catalogDisplayName ?? '') + value;
    }
  }

  void handleEnd(String name) {
    if (name == 'title' || name == 'desc' || name == 'sub-title') {
      if ((!inProgramme || !skipProgrammeBody) &&
          preferEnglish &&
          (localizedText?.trim().isNotEmpty ?? false)) {
        if (name == 'title' && languagePriority > titlePriority) {
          title = localizedText;
          titlePriority = languagePriority;
        } else if (name == 'desc' && languagePriority > descPriority) {
          desc = localizedText;
          descPriority = languagePriority;
        } else if (name == 'sub-title' &&
            languagePriority > subtitlePriority) {
          subtitle = localizedText;
          subtitlePriority = languagePriority;
        }
      }
      localizedText = null;
      currentTextTag = null;
    } else if (name == 'display-name') {
      currentTextTag = null;
    } else if (name == 'programme') {
      if (!skipProgrammeBody) finalizeProgramme();
      inProgramme = false;
    } else if (name == 'channel') {
      final id = catalogChannelId;
      final displayName = catalogDisplayName;
      if (id != null && displayName != null) {
        channelNames.putIfAbsent(id, () => displayName.trim());
        if (knownChannelNames != null && knownChannelNames.isNotEmpty) {
          final key = canonicalChannelKey(displayName);
          if (key.isNotEmpty && knownChannelNames.contains(key)) {
            namedIds.add(id);
          }
        }
      }
    }
  }

  final tagStack = <String>[];
  final attrScratch = <String, String>{};
  var buffer = '';
  await for (final chunk in byteStream.transform(
      const Utf8Decoder(allowMalformed: true))) {
    if (chunk.isEmpty) continue;
    buffer = buffer.isEmpty ? chunk : buffer + chunk;
    var i = 0;
    final length = buffer.length;
    while (i < length) {
      final lt = buffer.indexOf('<', i);
      if (lt == -1) {
        if (currentTextTag != null) {
          var textEnd = length;
          final amp = buffer.lastIndexOf('&');
          if (amp >= i && buffer.indexOf(';', amp + 1) == -1) {
            // An entity may be split across the next network chunk.
            textEnd = amp;
          }
          if (textEnd > i) {
            handleText(_decodeXmlEntities(buffer.substring(i, textEnd)));
            i = textEnd;
          }
        } else {
          i = length;
        }
        break;
      }
      if (lt > i) {
        if (currentTextTag != null) {
          handleText(_decodeXmlEntities(buffer.substring(i, lt)));
        }
        i = lt;
      }
      final tokenEnd = _scanTokenEnd(buffer, i);
      if (tokenEnd == -1) break;
      final c1 = buffer.codeUnitAt(i + 1);
      if (c1 == 33) {
        // '!'
        if (buffer.startsWith('<!--', i)) {
          // Comment — ignore.
        } else if (buffer.startsWith('<![CDATA[', i)) {
          if (currentTextTag != null) {
            handleText(buffer.substring(i + 9, tokenEnd - 3));
          }
        }
        // DOCTYPE or other declaration — ignore.
      } else if (c1 == 63) {
        // Processing instruction — ignore.
      } else if (c1 == 47) {
        // '<?' handled above; this is an end tag.
        final nameEnd = tokenEnd - 1;
        var q = i + 2;
        while (q < nameEnd && !_isXmlSpace(buffer.codeUnitAt(q))) {
          q++;
        }
        final name = buffer.substring(i + 2, q);
        if (name.isEmpty ||
            tagStack.isEmpty ||
            tagStack.removeLast() != name) {
          throw FormatException('Unexpected closing tag </$name>');
        }
        handleEnd(name);
      } else {
        // Start tag.
        var p = i + 1;
        final nameLimit = tokenEnd - 1;
        while (p < nameLimit &&
            !_isXmlSpace(buffer.codeUnitAt(p)) &&
            buffer.codeUnitAt(p) != 47) {
          p++;
        }
        final name = buffer.substring(i + 1, p);
        if (name.isEmpty || !_isXmlNameStart(name.codeUnitAt(0))) {
          throw const FormatException('Invalid XML tag');
        }
        var close = tokenEnd - 2;
        while (close >= p && _isXmlSpace(buffer.codeUnitAt(close))) {
          close--;
        }
        final selfClosing = close >= p && buffer.codeUnitAt(close) == 47;
        final attrEnd = selfClosing ? close : tokenEnd - 1;
        Map<String, String> attrs = const {};
        if (name == 'programme' ||
            name == 'channel' ||
            (preferEnglish &&
                (name == 'title' ||
                    name == 'desc' ||
                    name == 'sub-title'))) {
          attrScratch.clear();
          _parseAttributes(buffer, p, attrEnd, attrScratch);
          attrs = attrScratch;
        }
        if (!selfClosing) tagStack.add(name);
        handleStart(name, selfClosing, attrs);
      }
      i = tokenEnd;
      if (pending.length >= batchSize) await flush();
    }
    buffer = i >= buffer.length ? '' : buffer.substring(i);
  }
  if (buffer.isNotEmpty) {
    if (buffer.codeUnitAt(0) == 60) {
      throw const FormatException('Unexpected end of XML input');
    }
    if (currentTextTag != null) handleText(_decodeXmlEntities(buffer));
  }
  if (tagStack.isNotEmpty) {
    throw const FormatException('Unclosed XML element');
  }
  await flush();

  return (stored: stored, channelNames: channelNames, nowPlaying: nowPlaying);
}

bool _isXmlSpace(int c) => c == 32 || c == 10 || c == 13 || c == 9;

bool _isXmlNameStart(int c) =>
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    c == 95 ||
    c == 58 ||
    c >= 128;

bool _isXmlNameChar(int c) =>
    _isXmlNameStart(c) || (c >= 48 && c <= 57) || c == 45 || c == 46;

bool _isPrefixOf(String s, int start, String marker) {
  final remaining = s.length - start;
  return remaining < marker.length &&
      marker.startsWith(s.substring(start));
}

int _scanTagEnd(String s, int start) {
  int? quote;
  for (var i = start + 1; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 62) {
      return i + 1;
    } else if (c == 60) {
      throw const FormatException('Unexpected "<" inside a tag');
    }
  }
  return -1;
}

int _scanDeclarationEnd(String s, int start) {
  var bracketDepth = 0;
  int? quote;
  for (var i = start + 2; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == 34 || c == 39) {
      quote = c;
    } else if (c == 91) {
      bracketDepth++;
    } else if (c == 93 && bracketDepth > 0) {
      bracketDepth--;
    } else if (c == 62 && bracketDepth == 0) {
      return i + 1;
    }
  }
  return -1;
}

/// Returns the exclusive end offset of the XML token starting at [start], or
/// -1 when more input is needed before the token can be classified.
int _scanTokenEnd(String s, int start) {
  if (start + 1 >= s.length) return -1;
  final c = s.codeUnitAt(start + 1);
  if (c == 33) {
    if (s.startsWith('<!--', start)) {
      final end = s.indexOf('-->', start + 4);
      return end < 0 ? -1 : end + 3;
    }
    if (s.startsWith('<![CDATA[', start)) {
      final end = s.indexOf(']]>', start + 9);
      return end < 0 ? -1 : end + 3;
    }
    if (_isPrefixOf(s, start, '<!--') ||
        _isPrefixOf(s, start, '<![CDATA[')) {
      return -1;
    }
    return _scanDeclarationEnd(s, start);
  }
  if (c == 63) {
    final end = s.indexOf('?>', start + 2);
    return end < 0 ? -1 : end + 2;
  }
  return _scanTagEnd(s, start);
}

void _parseAttributes(String s, int from, int to, Map<String, String> out) {
  var p = from;
  while (p < to) {
    while (p < to && _isXmlSpace(s.codeUnitAt(p))) {
      p++;
    }
    if (p >= to) break;
    final nameStart = p;
    if (!_isXmlNameStart(s.codeUnitAt(p))) {
      throw const FormatException('Invalid XML attribute');
    }
    p++;
    while (p < to && _isXmlNameChar(s.codeUnitAt(p))) {
      p++;
    }
    final name = s.substring(nameStart, p);
    while (p < to && _isXmlSpace(s.codeUnitAt(p))) {
      p++;
    }
    if (p >= to || s.codeUnitAt(p) != 61) {
      throw const FormatException('Expected "=" in XML attribute');
    }
    p++;
    while (p < to && _isXmlSpace(s.codeUnitAt(p))) {
      p++;
    }
    if (p >= to) throw const FormatException('Missing XML attribute quote');
    final quote = s.codeUnitAt(p);
    if (quote != 34 && quote != 39) {
      throw const FormatException('Missing XML attribute quote');
    }
    p++;
    final valueStart = p;
    while (p < to && s.codeUnitAt(p) != quote) {
      p++;
    }
    if (p >= to) {
      throw const FormatException('Unterminated XML attribute');
    }
    out[name] = _decodeXmlEntities(s.substring(valueStart, p));
    p++;
  }
}

String _decodeXmlEntities(String raw) {
  var amp = raw.indexOf('&');
  if (amp < 0) return raw;
  final out = StringBuffer();
  var start = 0;
  while (amp >= 0) {
    out.write(raw.substring(start, amp));
    final semi = raw.indexOf(';', amp + 1);
    if (semi < 0) throw const FormatException('Unterminated XML entity');
    final entity = raw.substring(amp + 1, semi);
    if (entity == 'amp') {
      out.write('&');
    } else if (entity == 'lt') {
      out.write('<');
    } else if (entity == 'gt') {
      out.write('>');
    } else if (entity == 'quot') {
      out.write('"');
    } else if (entity == 'apos') {
      out.write("'");
    } else if (entity.startsWith('#')) {
      final hex = entity.length > 1 &&
          (entity.codeUnitAt(1) == 120 || entity.codeUnitAt(1) == 88);
      final code =
          int.parse(entity.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
      if (code < 0 || code > 0x10FFFF) {
        throw const FormatException('Invalid XML character reference');
      }
      out.writeCharCode(code);
    } else {
      throw FormatException('Unknown XML entity &$entity;');
    }
    start = semi + 1;
    amp = raw.indexOf('&', start);
  }
  out.write(raw.substring(start));
  return out.toString();
}

/// True when a guide's own channel id text matches a playlist channel name —
/// the only link available when the feed ships no <channel> directory.
bool _idNamesPlaylistChannel(String id, Set<String>? knownChannelNames) {
  if (knownChannelNames == null || knownChannelNames.isEmpty) return false;
  final key = canonicalChannelKey(id);
  return key.isNotEmpty && knownChannelNames.contains(key);
}

/// Parses XMLTV timestamps such as `20240101120000 +0000`.
DateTime _parseXmltvTime(String raw) {
  final cleaned = raw.trim();
  final datePart = cleaned.substring(0, 14);
  final year = int.parse(datePart.substring(0, 4));
  final month = int.parse(datePart.substring(4, 6));
  final day = int.parse(datePart.substring(6, 8));
  final hour = int.parse(datePart.substring(8, 10));
  final minute = int.parse(datePart.substring(10, 12));
  final second = int.parse(datePart.substring(12, 14));

  var offsetHours = 0;
  var offsetMinutes = 0;
  if (cleaned.length > 15) {
    final offsetPart = cleaned.substring(15).trim();
    final sign = offsetPart.startsWith('-') ? -1 : 1;
    final digits = offsetPart.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length >= 4) {
      offsetHours = sign * int.parse(digits.substring(0, 2));
      offsetMinutes = sign * int.parse(digits.substring(2, 4));
    }
  }

  return DateTime.utc(year, month, day, hour, minute, second)
      .subtract(Duration(hours: offsetHours, minutes: offsetMinutes))
      .toLocal();
}
