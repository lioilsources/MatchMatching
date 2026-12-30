import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/identity.dart';
import '../../core/log/log_bus.dart';
import '../../protocol/beacon.dart';
import '../../protocol/constants.dart';
import '../backend_event.dart';
import '../lobby_backend.dart';

/// Android Nearby Connections (P2P_STAR) via a hand-rolled platform channel
/// — true P2P, no router needed. The Kotlin side
/// (android/.../NearbyBackend.kt) is a dumb pipe.
///
/// The beacon travels as the Nearby *endpoint name*, compactly encoded
/// (endpoint names are size-limited): `MM|v|hostInstanceId|members|max|name`.
class NearbyBackend implements LobbyBackend {
  NearbyBackend({required this.log});

  final LogBus log;

  static const _methods = MethodChannel('mm/nearby');
  static const _events = EventChannel('mm/nearby/events');

  final _out = StreamController<BackendEvent>.broadcast();
  StreamSubscription<dynamic>? _nativeSub;

  @override
  String get name => 'nearby';

  @override
  BackendCapabilities get capabilities =>
      const BackendCapabilities(needsPermissions: true);

  @override
  Stream<BackendEvent> get events => _out.stream;

  static String encodeEndpointName(LobbyBeacon beacon) => [
        'MM',
        '${beacon.protocolVersion}',
        beacon.hostInstanceId,
        '${beacon.members}',
        '${beacon.maxMembers}',
        beacon.hostName.replaceAll('|', '/'),
      ].join('|');

  static LobbyBeacon? decodeEndpointName(String name) {
    final parts = name.split('|');
    if (parts.length < 6 || parts[0] != 'MM') return null;
    final id = parts[2];
    if (id.isEmpty) return null;
    return LobbyBeacon(
      protocolVersion: int.tryParse(parts[1]) ?? 0,
      hostInstanceId: id,
      hostName: parts.sublist(5).join('|'),
      members: int.tryParse(parts[3]) ?? 1,
      maxMembers:
          int.tryParse(parts[4]) ?? ProtocolConstants.maxMembersDefault,
    );
  }

  @override
  Future<bool> ensurePermissions() async {
    final granted =
        await _methods.invokeMethod<bool>('ensurePermissions') ?? false;
    log.permission('Nearby permissions granted: $granted');
    return granted;
  }

  @override
  Future<void> initialize(Identity identity) async {
    _nativeSub ??= _events.receiveBroadcastStream().listen(_onNative);
    await _methods.invokeMethod('initialize', {
      'displayName': identity.displayName,
      'instanceId': identity.instanceId,
    });
  }

  void _onNative(dynamic raw) {
    final map = (raw as Map).cast<String, dynamic>();
    switch (map['event']) {
      case 'native':
        log.native(map['text'] as String? ?? '?');
      case 'peerFound':
        final beacon =
            decodeEndpointName(map['endpointName'] as String? ?? '');
        if (beacon == null) {
          log.native(
              'Nearby found ${map['peerId']} with foreign name — ignored');
          return;
        }
        _out.add(PeerFound(
          peerId: map['peerId'] as String,
          beacon: beacon,
          source: DiscoverySource.native,
        ));
      case 'peerLost':
        _out.add(PeerLost(
            peerId: map['peerId'] as String,
            source: DiscoverySource.native));
      case 'peerConnected':
        _out.add(PeerConnected(peerId: map['peerId'] as String));
      case 'peerDisconnected':
        _out.add(PeerDisconnected(
            peerId: map['peerId'] as String,
            reason: map['reason'] as String? ?? ''));
      case 'data':
        final data = map['data'];
        _out.add(DataReceived(
          peerId: map['peerId'] as String,
          bytes: data is Uint8List ? data : Uint8List(0),
        ));
      case 'error':
        _out.add(BackendErrorEvent(
          operation: map['operation'] as String? ?? '?',
          message: map['message'] as String? ?? '?',
        ));
      default:
        log.native('Nearby unknown event: $map');
    }
  }

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) =>
      _methods.invokeMethod('startAdvertising', {
        'endpointName': encodeEndpointName(beacon),
      });

  @override
  Future<void> stopAdvertising() => _methods.invokeMethod('stopAdvertising');

  @override
  Future<void> startBrowsing() => _methods.invokeMethod('startBrowsing');

  @override
  Future<void> stopBrowsing() => _methods.invokeMethod('stopBrowsing');

  @override
  Future<void> connect(String peerId) =>
      _methods.invokeMethod('connect', {'peerId': peerId});

  @override
  Future<void> disconnect(String peerId) =>
      _methods.invokeMethod('disconnect', {'peerId': peerId});

  @override
  Future<void> sendTo(String peerId, Uint8List bytes) =>
      _methods.invokeMethod('sendTo', {'peerId': peerId, 'data': bytes});

  @override
  Future<void> stopAll() => _methods.invokeMethod('stopAll');

  @override
  Future<void> dispose() async {
    await stopAll();
    await _nativeSub?.cancel();
    await _out.close();
  }
}

/// Android-only glue for the LAN backend: many devices silently drop
/// inbound multicast/broadcast without a held MulticastLock (doodlebugs +
/// Kiran lesson). Exposed through the same channel as Nearby.
Future<bool> acquireAndroidMulticastLock(LogBus log) async {
  try {
    await const MethodChannel('mm/nearby')
        .invokeMethod('acquireMulticastLock');
    log.permission('Android MulticastLock acquired');
    return true;
  } catch (e) {
    log.permission('Android MulticastLock failed: $e');
    return true; // LAN can still work unicast/TCP — don't block on it
  }
}
