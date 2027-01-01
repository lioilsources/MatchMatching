import 'dart:async';

import 'package:flutter/services.dart';

import 'package:match_matching_lobby/backend.dart';

/// iOS and macOS MultipeerConnectivity via a hand-rolled platform channel — true P2P,
/// works with no router at all (AWDL + Bluetooth). The Swift side
/// (darwin/match_matching_p2p/Sources/match_matching_p2p/MultipeerBackend.swift) is a dumb pipe; every native callback
/// lands in the log under NATIVE before the orchestrator interprets it.
class MultipeerBackend implements LobbyBackend {
  MultipeerBackend({required this.log});

  final LogBus log;

  static const _methods = MethodChannel('mm/multipeer');
  static const _events = EventChannel('mm/multipeer/events');

  final _out = StreamController<BackendEvent>.broadcast();
  StreamSubscription<dynamic>? _nativeSub;

  @override
  String get name => 'multipeer';

  @override
  BackendCapabilities get capabilities => const BackendCapabilities(
        // The MC invitation is issued through the live browser; stopping the
        // browser cancels the in-flight invite (doodlebugs lesson).
        keepBrowsingUntilConnected: true,
        // MCSession.disconnect() drops the whole session — a host cannot kick
        // one member (Swift side logs the attempt and does nothing).
        canDisconnectIndividualPeers: false,
        // discoveryInfo is immutable per advertiser, so every member-count
        // refresh restarts the advertiser: browsers see lost+found and an
        // invitation already in flight can die with it.
        advertiseRefreshIsDisruptive: true,
        // kMCSessionMaximumNumberOfPeers, local peer included.
        maxSessionMembers: ProtocolConstants.multipeerMaxSessionMembers,
      );

  @override
  Stream<BackendEvent> get events => _out.stream;

  @override
  Future<bool> ensurePermissions() async {
    // iOS has no query/request API for the Local Network permission — the
    // prompt fires on first advertise/browse. The log heuristic ("0 peers,
    // 0 events for long") is the only detection.
    log.permission('MC: local-network prompt appears on first use (no API)');
    return true;
  }

  @override
  Future<void> initialize(Identity identity) async {
    _nativeSub ??= _events.receiveBroadcastStream().listen(_onNative);
    await _methods.invokeMethod('initialize', {
      'displayName': identity.displayName,
      'instanceId': identity.instanceId,
      'serviceType': ProtocolConstants.multipeerServiceType,
    });
  }

  void _onNative(dynamic raw) {
    final map = (raw as Map).cast<String, dynamic>();
    switch (map['event']) {
      case 'native':
        log.native(map['text'] as String? ?? '?');
      case 'peerFound':
        final info = (map['info'] as Map? ?? {}).cast<String, String>();
        final beacon = beaconFromInfo(info);
        if (beacon == null) {
          log.native('MC found ${map['peerId']} without lobby info — ignored');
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
        log.native('MC unknown event: $map');
    }
  }

  static Map<String, String> infoFromBeacon(LobbyBeacon beacon) => {
        'id': beacon.hostInstanceId,
        'name': beacon.hostName,
        'v': '${beacon.protocolVersion}',
        'members': '${beacon.members}',
        'max': '${beacon.maxMembers}',
        if (beacon.lobbyKey.isNotEmpty) 'key': beacon.lobbyKey,
        if (beacon.appVersion != 0) 'av': '${beacon.appVersion}',
        if (beacon.locked) 'locked': '1',
      };

  static LobbyBeacon? beaconFromInfo(Map<String, String> info) {
    final id = info['id'];
    if (id == null || id.isEmpty) return null;
    return LobbyBeacon(
      protocolVersion: int.tryParse(info['v'] ?? '') ?? 0,
      hostInstanceId: id,
      hostName: info['name'] ?? '?',
      members: int.tryParse(info['members'] ?? '') ?? 1,
      maxMembers: int.tryParse(info['max'] ?? '') ??
          ProtocolConstants.maxMembersDefault,
      lobbyKey: info['key'] ?? '',
      appVersion: int.tryParse(info['av'] ?? '') ?? 0,
      locked: info['locked'] == '1',
    );
  }

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) =>
      _methods.invokeMethod('startAdvertising', {
        'info': infoFromBeacon(beacon),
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
