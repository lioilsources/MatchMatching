import 'dart:convert';
import 'dart:typed_data';

import 'constants.dart';

/// One lobby member as carried in welcome/roster messages.
class RosterEntry {
  const RosterEntry({
    required this.instanceId,
    required this.displayName,
    required this.isHost,
  });

  final String instanceId;
  final String displayName;
  final bool isHost;

  Map<String, dynamic> toJson() => {
        'instanceId': instanceId,
        'displayName': displayName,
        'isHost': isHost,
      };

  static RosterEntry fromJson(Map<String, dynamic> json) => RosterEntry(
        instanceId: json['instanceId'] as String,
        displayName: json['displayName'] as String? ?? '?',
        isHost: json['isHost'] as bool? ?? false,
      );

  @override
  String toString() =>
      '$displayName(${instanceId.substring(0, 8)}${isHost ? ',host' : ''})';
}

/// Every in-session message is a UTF-8 JSON object with a "type" field.
/// Unknown types and unknown fields MUST be ignored (forward compatibility).
sealed class LobbyMessage {
  const LobbyMessage();

  String get type;

  Map<String, dynamic> toJson();

  Uint8List encode() => utf8.encode(jsonEncode(toJson()));

  /// Returns null for malformed bytes or JSON without a known shape —
  /// callers log and ignore, never crash.
  static LobbyMessage? decode(List<int> bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
    if (json is! Map<String, dynamic>) return null;
    return fromJson(json);
  }

  static LobbyMessage? fromJson(Map<String, dynamic> json) {
    try {
      return switch (json['type']) {
        'hello' => HelloMessage(
            protocolVersion: json['v'] as int? ?? 0,
            instanceId: json['instanceId'] as String,
            displayName: json['displayName'] as String? ?? '?',
            appVersion: json['av'] as int? ?? 0,
          ),
        'welcome' => WelcomeMessage(
            protocolVersion: json['v'] as int? ?? 0,
            lobbyId: json['lobbyId'] as String,
            roster: _roster(json['roster']),
          ),
        'reject' => RejectMessage(reason: json['reason'] as String? ?? '?'),
        'roster' => RosterMessage(roster: _roster(json['roster'])),
        'chat' => ChatMessage(
            fromInstanceId: json['from'] as String,
            fromName: json['fromName'] as String? ?? '?',
            seq: json['seq'] as int? ?? 0,
            text: json['text'] as String? ?? '',
            sentAtMs: json['sentAtMs'] as int? ?? 0,
          ),
        'ping' => PingMessage(
            nonce: json['nonce'] as int, t0Ms: json['t0Ms'] as int? ?? 0),
        'pong' => PongMessage(
            nonce: json['nonce'] as int, t0Ms: json['t0Ms'] as int? ?? 0),
        'data' => AppDataMessage(
            payload: (json['payload'] as Map).cast<String, dynamic>()),
        'bye' => ByeMessage(instanceId: json['instanceId'] as String? ?? ''),
        _ => null,
      };
    } catch (_) {
      return null; // known type but malformed fields
    }
  }

  static List<RosterEntry> _roster(Object? raw) => [
        for (final e in (raw as List? ?? const []))
          RosterEntry.fromJson((e as Map).cast<String, dynamic>()),
      ];
}

/// client -> host, immediately after transport-level connect.
class HelloMessage extends LobbyMessage {
  const HelloMessage({
    this.protocolVersion = ProtocolConstants.protocolVersion,
    required this.instanceId,
    required this.displayName,
    this.appVersion = 0,
  });

  final int appVersion;
  final int protocolVersion;
  final String instanceId;
  final String displayName;

  @override
  String get type => 'hello';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'v': protocolVersion,
        'instanceId': instanceId,
        'displayName': displayName,
        if (appVersion != 0) 'av': appVersion,
      };
}

/// host -> client, accepting it into the lobby.
class WelcomeMessage extends LobbyMessage {
  const WelcomeMessage({
    this.protocolVersion = ProtocolConstants.protocolVersion,
    required this.lobbyId,
    required this.roster,
  });

  final int protocolVersion;

  /// The host's instanceId — a lobby is identified by who hosts it.
  final String lobbyId;
  final List<RosterEntry> roster;

  @override
  String get type => 'welcome';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'v': protocolVersion,
        'lobbyId': lobbyId,
        'roster': [for (final e in roster) e.toJson()],
      };
}

/// host -> client, refusing it (version mismatch, lobby full, ...).
class RejectMessage extends LobbyMessage {
  const RejectMessage({required this.reason});

  final String reason;

  @override
  String get type => 'reject';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'reason': reason};
}

/// host -> all members, on every membership change.
class RosterMessage extends LobbyMessage {
  const RosterMessage({required this.roster});

  final List<RosterEntry> roster;

  @override
  String get type => 'roster';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'roster': [for (final e in roster) e.toJson()],
      };
}

/// any -> host -> relayed to all other members.
class ChatMessage extends LobbyMessage {
  const ChatMessage({
    required this.fromInstanceId,
    required this.fromName,
    required this.seq,
    required this.text,
    required this.sentAtMs,
  });

  final String fromInstanceId;
  final String fromName;

  /// Per-sender sequence number; lets receivers spot loss/reordering.
  final int seq;
  final String text;
  final int sentAtMs;

  @override
  String get type => 'chat';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'from': fromInstanceId,
        'fromName': fromName,
        'seq': seq,
        'text': text,
        'sentAtMs': sentAtMs,
      };
}

/// Either direction; pong echoes nonce+t0Ms so RTT is computed sender-side
/// without any clock synchronization between devices.
class PingMessage extends LobbyMessage {
  const PingMessage({required this.nonce, required this.t0Ms});

  final int nonce;
  final int t0Ms;

  @override
  String get type => 'ping';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'nonce': nonce, 't0Ms': t0Ms};
}

class PongMessage extends LobbyMessage {
  const PongMessage({required this.nonce, required this.t0Ms});

  final int nonce;
  final int t0Ms;

  @override
  String get type => 'pong';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'nonce': nonce, 't0Ms': t0Ms};
}

/// Opaque application payload between the host and one member. Never relayed:
/// the app on the host decides what each member may learn.
class AppDataMessage extends LobbyMessage {
  const AppDataMessage({required this.payload});

  final Map<String, dynamic> payload;

  @override
  String get type => 'data';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'payload': payload};
}

/// Graceful leave (client -> host, or host -> all before shutdown).
class ByeMessage extends LobbyMessage {
  const ByeMessage({required this.instanceId});

  final String instanceId;

  @override
  String get type => 'bye';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'instanceId': instanceId};
}
