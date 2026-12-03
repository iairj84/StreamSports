/// A station: one real-world channel that several playlists carry, and the
/// ordered members that can play it.
///
/// Membership is discovered by `lib/utils/station_seeding.dart` from the
/// catalogue and edited by the viewer (split, dismiss); it is never keyed to a
/// single playlist, because the whole point is naming one service across them.
/// `docs/superpowers/specs/2026-12-03-station-view-design.md` has the design and
/// `docs/superpowers/plans/2026-12-03-station-view-stage-1-plan.md` the stage
/// this file belongs to.
library;

/// One member's identity: the playlist it came from and its own raw id — the
/// same pair shape `PlaylistManager`'s `ChannelLink` record uses. Declared here
/// rather than reused from that service because the model layer must not import
/// a service (the service imports the models).
class StationMember {
  const StationMember({required this.playlistId, required this.rawId});

  final String playlistId;
  final String rawId;

  /// The same `'$playlistId::$rawId'` shape as `Channel.id`, so a member can be
  /// found in a favourite set or a resume key without a second mapping.
  String get channelId => '$playlistId::$rawId';

  Map<String, dynamic> toJson() => {'playlistId': playlistId, 'rawId': rawId};

  /// Null for anything that is not a complete pair — a station blob is stored
  /// data, so a truncated member is dropped rather than thrown over.
  static StationMember? fromJson(Object? json) {
    if (json is! Map) return null;
    final playlistId = json['playlistId'];
    final rawId = json['rawId'];
    if (playlistId is! String || rawId is! String) return null;
    if (playlistId.isEmpty || rawId.isEmpty) return null;
    return StationMember(playlistId: playlistId, rawId: rawId);
  }

  @override
  bool operator ==(Object other) =>
      other is StationMember &&
      other.playlistId == playlistId &&
      other.rawId == rawId;

  @override
  int get hashCode => Object.hash(playlistId, rawId);

  @override
  String toString() => channelId;
}

/// The blocking key for a pair of members, order-independent: recorded when the
/// viewer splits a station so seeding can never rejoin exactly that pair.
String stationPairKey(StationMember a, StationMember b) {
  final first = a.channelId;
  final second = b.channelId;
  return first.compareTo(second) <= 0 ? '$first|$second' : '$second|$first';
}

/// A named group of members. Two or more members make a station; a "station" of
/// one is a plain channel and seeding never produces one.
class Station {
  Station({
    required this.id,
    required List<StationMember> members,
    this.preferred,
    this.manual = false,
    this.splitFrom,
    Set<String> blockedKeys = const {},
  })  : members = List.unmodifiable(members),
        blockedKeys = Set.unmodifiable(blockedKeys);

  /// Opaque and stable across reseeds and member churn — never a channel id, so
  /// a member leaving the catalogue cannot invalidate it.
  final String id;

  final List<StationMember> members;

  /// The viewer's explicit pick. Wins over every automatic rule while it is
  /// still a member; cleared by [withoutMember] when it goes.
  final StationMember? preferred;

  /// The viewer edited this station (split from it or dismissed a member pair).
  /// Seeding leaves manual stations exactly as they are.
  final bool manual;

  /// [stationPairKey]s this station must never rejoin, so a viewer's split
  /// survives the next catalogue load.
  final Set<String> blockedKeys;

  /// The station a split or a dismissal set this one aside from. Present only
  /// on what that action produced, so the Stations screen can offer to put the
  /// feeds back together — the blocks stop an automatic reseed from rejoining
  /// them, but a viewer who changes their mind must still be able to.
  final String? splitFrom;

  bool get isStation => members.length > 1;

  bool hasMember(StationMember member) => members.contains(member);

  /// Members appended in order, skipping any already present. Idempotent.
  List<StationMember> withMembers(Iterable<StationMember> extra) {
    final out = [...members];
    final seen = {...members};
    for (final member in extra) {
      if (seen.add(member)) out.add(member);
    }
    return out;
  }

  /// This station minus [member], or null when fewer than two would remain —
  /// a single leftover is not a station and must not be rendered as one.
  Station? withoutMember(StationMember member) {
    final rest = members.where((m) => m != member).toList();
    if (rest.length < 2) return null;
    return Station(
      id: id,
      members: rest,
      preferred: preferred == member ? null : preferred,
      manual: true,
      splitFrom: splitFrom,
      blockedKeys: blockedKeys,
    );
  }

  /// What the row is called: the shortest member name that is not empty, ties
  /// broken by member order — "ESPN" beats "SPT | ESPN" and "ESPN *", and the
  /// label is always a real channel's name rather than an invented one.
  String labelFor(String Function(StationMember member) nameOf) {
    String? best;
    for (final member in members) {
      final name = nameOf(member).trim();
      if (name.isEmpty) continue;
      if (best == null || name.length < best.length) best = name;
    }
    return best ?? '';
  }

  Station copyWith({
    List<StationMember>? members,
    StationMember? preferred,
    bool clearPreferred = false,
    bool? manual,
    String? splitFrom,
    Set<String>? blockedKeys,
  }) =>
      Station(
        id: id,
        members: members ?? this.members,
        preferred: clearPreferred ? null : (preferred ?? this.preferred),
        manual: manual ?? this.manual,
        splitFrom: splitFrom ?? this.splitFrom,
        blockedKeys: blockedKeys ?? this.blockedKeys,
      );

  /// Members in order, blocked keys sorted, so two identical states always
  /// produce identical JSON — the reseed idempotency test compares exactly this.
  Map<String, dynamic> toJson() => {
        'id': id,
        'members': [for (final member in members) member.toJson()],
        if (preferred != null) 'preferred': preferred!.toJson(),
        'manual': manual,
        if (splitFrom != null) 'splitFrom': splitFrom,
        if (blockedKeys.isNotEmpty) 'blockedKeys': blockedKeys.toList()..sort(),
      };

  /// Null for a blob entry that cannot be a station: no id, or no members. A
  /// preferred member that is not in [members] is dropped instead of kept, so a
  /// stale pick can never override the order.
  static Station? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final members = <StationMember>[];
    final rawMembers = json['members'];
    if (rawMembers is List) {
      for (final raw in rawMembers) {
        final member = StationMember.fromJson(raw);
        if (member != null && !members.contains(member)) members.add(member);
      }
    }
    if (members.isEmpty) return null;
    final parsedPreferred = StationMember.fromJson(json['preferred']);
    final blocked = <String>{};
    final rawBlocked = json['blockedKeys'];
    if (rawBlocked is List) {
      for (final key in rawBlocked) {
        if (key is String && key.isNotEmpty) blocked.add(key);
      }
    }
    return Station(
      id: id,
      members: members,
      preferred: members.contains(parsedPreferred) ? parsedPreferred : null,
      manual: json['manual'] == true,
      splitFrom: json['splitFrom'] is String &&
              (json['splitFrom'] as String).isNotEmpty
          ? json['splitFrom'] as String
          : null,
      blockedKeys: blocked,
    );
  }

  @override
  String toString() => 'Station($id, ${members.length} members)';
}
