import 'dart:convert';
import 'dart:typed_data';

import 'constants.dart';

/// The discovery advertisement. Sent as raw JSON bytes in UDP datagrams
/// (broadcast + multicast) and mirrored into mDNS TXT records / native
/// discovery info on the platform backends.
class LobbyBeacon {
  const LobbyBeacon({
    this.app = ProtocolConstants.appId,
    this.protocolVersion = ProtocolConstants.protocolVersion,
    required this.hostInstanceId,
    required this.hostName,
    this.tcpPort = 0,
    required this.members,
    this.maxMembers = ProtocolConstants.maxMembersDefault,
    this.lobbyKey = '',
    this.appVersion = 0,
    this.locked = false,
  });

  final String app;
  final int protocolVersion;
  final String hostInstanceId;
  final String hostName;

  /// Where the host's TCP session listens (LAN backend only; 0 = N/A).
  final int tcpPort;
  final int members;
  final int maxMembers;

  /// Isolates apps (or groups) sharing one network: browsers ignore beacons
  /// whose key differs from their own (docs/PROTOCOL.md §5).
  final String lobbyKey;

  /// The app's own message version (0 = not used). A lobby with another
  /// version stays visible so the user can be told to update.
  final int appVersion;

  /// The game is running; only members who dropped out may come back.
  final bool locked;

  bool get isFull => members >= maxMembers;

  LobbyBeacon copyWith({int? members, int? tcpPort}) => LobbyBeacon(
        app: app,
        protocolVersion: protocolVersion,
        hostInstanceId: hostInstanceId,
        hostName: hostName,
        tcpPort: tcpPort ?? this.tcpPort,
        members: members ?? this.members,
        maxMembers: maxMembers,
        lobbyKey: lobbyKey,
        appVersion: appVersion,
        locked: locked,
      );

  Map<String, dynamic> toJson() => {
        'app': app,
        'v': protocolVersion,
        'hostInstanceId': hostInstanceId,
        'hostName': hostName,
        'tcpPort': tcpPort,
        'members': members,
        'maxMembers': maxMembers,
        if (lobbyKey.isNotEmpty) 'lobbyKey': lobbyKey,
        if (appVersion != 0) 'av': appVersion,
        if (locked) 'locked': true,
      };

  Uint8List encode() => utf8.encode(jsonEncode(toJson()));

  /// Null for anything that isn't a valid beacon of our app — the discovery
  /// port sees arbitrary traffic and must never crash on it.
  static LobbyBeacon? decode(List<int> bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
    if (json is! Map<String, dynamic>) return null;
    return fromJson(json);
  }

  static LobbyBeacon? fromJson(Map<String, dynamic> json) {
    if (json['app'] != ProtocolConstants.appId) return null;
    final hostInstanceId = json['hostInstanceId'];
    if (hostInstanceId is! String || hostInstanceId.isEmpty) return null;
    return LobbyBeacon(
      protocolVersion: json['v'] as int? ?? 0,
      hostInstanceId: hostInstanceId,
      hostName: json['hostName'] as String? ?? '?',
      tcpPort: json['tcpPort'] as int? ?? 0,
      members: json['members'] as int? ?? 1,
      maxMembers:
          json['maxMembers'] as int? ?? ProtocolConstants.maxMembersDefault,
      lobbyKey: json['lobbyKey'] as String? ?? '',
      appVersion: json['av'] as int? ?? 0,
      locked: json['locked'] as bool? ?? false,
    );
  }

  @override
  String toString() => 'lobby of $hostName(${hostInstanceId.substring(0, 8)}) '
      '$members/$maxMembers${tcpPort != 0 ? ' tcp:$tcpPort' : ''}';
}
