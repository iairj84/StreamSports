import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/station.dart';

const _a = StationMember(playlistId: 'one', rawId: 'espn');
const _b = StationMember(playlistId: 'two', rawId: 'espn');

void main() {
  group('StationMember', () {
    test('round-trips and compares by value', () {
      expect(StationMember.fromJson(_a.toJson()), _a);
      expect(_a, isNot(_b));
      final set = {_a}..add(_a);
      expect(set.length, 1);
      expect(_a.channelId, 'one::espn');
    });

    test('drops incomplete pairs instead of throwing', () {
      expect(StationMember.fromJson(null), isNull);
      expect(StationMember.fromJson('nonsense'), isNull);
      expect(StationMember.fromJson({'playlistId': 'one'}), isNull);
      expect(
          StationMember.fromJson({'playlistId': '', 'rawId': 'espn'}), isNull);
      expect(
          StationMember.fromJson({'playlistId': 'one', 'rawId': 7}), isNull);
    });
  });

  group('stationPairKey', () {
    test('is order-independent so a split blocks both directions', () {
      expect(stationPairKey(_a, _b), stationPairKey(_b, _a));
      expect(stationPairKey(_a, _b), 'one::espn|two::espn');
    });
  });

  group('Station', () {
    test('round-trips every field, with blocked keys sorted', () {
      final station = Station(
        id: 'station-1',
        members: const [_a, _b],
        preferred: _b,
        manual: true,
        splitFrom: 'gone',
        blockedKeys: {'two::espn|three::espn', 'one::espn|two::espn'},
      );
      final json = station.toJson();
      expect(json['blockedKeys'], ['one::espn|two::espn', 'two::espn|three::espn']);
      final back = Station.fromJson(jsonDecode(jsonEncode(json)));
      expect(back, isNotNull);
      expect(back!.id, 'station-1');
      expect(back.members, [_a, _b]);
      expect(back.preferred, _b);
      expect(back.manual, isTrue);
      expect(back.splitFrom, 'gone');
      expect(back.blockedKeys, station.blockedKeys);
    });

    test('two identical states serialise identically', () {
      String seed(int _) => jsonEncode(Station(
            id: 'station-1',
            members: const [_a, _b],
            blockedKeys: {'b|c', 'a|b'},
          ).toJson());
      expect(seed(1), seed(2));
    });

    test('a corrupt entry is dropped, not repaired into a station', () {
      expect(Station.fromJson(null), isNull);
      expect(Station.fromJson({'members': [_a.toJson()]}), isNull);
      expect(Station.fromJson({'id': ''}), isNull);
      expect(Station.fromJson({'id': 's', 'members': []}), isNull);
      expect(Station.fromJson({'id': 's', 'members': 'nope'}), isNull);
    });

    test('unknown keys and duplicate members are tolerated', () {
      final station = Station.fromJson({
        'id': 's',
        'members': [_a.toJson(), _a.toJson(), _b.toJson()],
        'future': 'ignored',
      });
      expect(station!.members, [_a, _b]);
    });

    test('a preferred member outside the member list is dropped', () {
      final station = Station.fromJson({
        'id': 's',
        'members': [_a.toJson(), _b.toJson()],
        'preferred': const StationMember(playlistId: 'three', rawId: 'espn')
            .toJson(),
      });
      expect(station!.preferred, isNull);
    });

    test('withoutMember returns null below two members', () {
      expect(Station(id: 's', members: const [_a, _b]).withoutMember(_b), isNull);
    });

    test('withoutMember keeps a surviving pick and clears a removed one', () {
      const c = StationMember(playlistId: 'three', rawId: 'espn');
      final kept = Station(id: 's', members: const [_a, _b, c], preferred: _a);
      final afterKept = kept.withoutMember(_b)!;
      expect(afterKept.members, [_a, c]);
      expect(afterKept.preferred, _a);
      expect(afterKept.manual, isTrue);
      final lost = Station(id: 's', members: const [_a, _b, c], preferred: _b);
      expect(lost.withoutMember(_b)!.preferred, isNull);
    });

    test('withMembers appends once and keeps order', () {
      final station = Station(id: 's', members: const [_a]);
      expect(station.withMembers([_b, _a, _b]), [_a, _b]);
    });

    test('label picks the shortest non-empty name, ties by order', () {
      final station = Station(id: 's', members: const [_a, _b]);
      String nameOf(StationMember member) =>
          member.playlistId == 'one' ? 'SPT | ESPN' : 'ESPN *';
      expect(station.labelFor(nameOf), 'ESPN *');
      expect(
          Station(id: 's', members: const [_a, _b])
              .labelFor((m) => m.playlistId == 'one' ? 'ESPN' : 'ESPN *'),
          'ESPN');
      expect(Station(id: 's', members: const [_a]).labelFor((_) => '  '), '');
    });

    test('isStation needs two members', () {
      expect(Station(id: 's', members: const [_a]).isStation, isFalse);
      expect(Station(id: 's', members: const [_a, _b]).isStation, isTrue);
    });
  });
}
