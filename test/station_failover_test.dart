import 'package:flutter_test/flutter_test.dart';

import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/station_failover.dart';

Channel _channel(String playlist, String rawId) => Channel(
      id: '$playlist::$rawId',
      rawId: rawId,
      playlistId: playlist,
      name: 'ESPN',
      group: 'Sports',
      url: 'https://example.invalid/$rawId',
    );

void main() {
  final a = _channel('p', 'a');
  final b = _channel('q', 'b');
  final c = _channel('r', 'c');
  late DateTime now;
  late StationFailures failures;

  setUp(() {
    now = DateTime(2026, 12, 3, 12);
    failures = StationFailures(now: () => now);
  });

  bool usable(Channel channel) => true;

  test('the first usable candidate that is not playing now wins', () {
    expect(
        failures.nextTarget(candidates: [b, c], current: a, usable: usable), b);
  });

  test('the current channel is skipped even when it leads the list', () {
    expect(
        failures.nextTarget(candidates: [a, b], current: a, usable: usable), b);
  });

  test('the order the list arrives in is the order tried', () {
    expect(
        failures.nextTarget(candidates: [c, b], current: a, usable: usable), c);
  });

  test('an unusable candidate is skipped', () {
    expect(
        failures.nextTarget(
            candidates: [b, c], current: a, usable: (ch) => ch.id == c.id),
        c);
  });

  test('a demoted candidate is skipped', () {
    failures.demote(b.id);
    expect(
        failures.nextTarget(candidates: [b, c], current: a, usable: usable), c);
  });

  test('everything demoted exhausts the list instead of circling back', () {
    failures.demote(b.id);
    expect(
        failures.nextTarget(candidates: [b], current: a, usable: usable),
        isNull);
  });

  test('a two-feed station cannot bounce', () {
    // A stalled and B took over…
    final first = failures.nextTarget(
        candidates: [b], current: a, usable: usable);
    expect(first, b);
    failures.demote(a.id);
    // …then B stalls: A is demoted and B is playing, so there is nowhere to go.
    expect(
        failures.nextTarget(candidates: [a], current: b, usable: usable),
        isNull);
  });

  test('demotion expires after the cooldown', () {
    failures.demote(b.id);
    now = now.add(const Duration(minutes: 29));
    expect(failures.isDemoted(b.id), isTrue);
    now = now.add(const Duration(minutes: 2));
    expect(failures.isDemoted(b.id), isFalse);
    expect(
        failures.nextTarget(candidates: [b], current: a, usable: usable), b);
  });

  test('clearing one demotion leaves the others', () {
    failures
      ..demote(b.id)
      ..demote(c.id);
    failures.clear(b.id);
    expect(failures.isDemoted(b.id), isFalse);
    expect(failures.isDemoted(c.id), isTrue);
  });

  test('clearAll forgets every failure', () {
    failures
      ..demote(b.id)
      ..demote(c.id)
      ..clearAll();
    expect(failures.isDemoted(b.id), isFalse);
    expect(failures.isDemoted(c.id), isFalse);
  });
}
