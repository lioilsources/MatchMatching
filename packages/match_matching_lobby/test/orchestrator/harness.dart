import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/backend/fake_backend.dart';
import 'package:match_matching_lobby/src/backend/lobby_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';

const myId = 'mmmmmmmm-0000-4000-8000-000000000000';
const hostIdA = 'aaaaaaaa-0000-4000-8000-00000000000a';
const hostIdB = 'bbbbbbbb-0000-4000-8000-00000000000b';
const peerA = 'peer-a';
const peerB = 'peer-b';

/// One orchestrator wired to a scriptable FakeBackend, plus the shorthand
/// every state-machine test needs. Runs under fake_async — the caller drives
/// time explicitly.
class Harness {
  Harness({
    BackendCapabilities capabilities = const BackendCapabilities(),
    bool permissionsResult = true,
    Duration permissionDelay = Duration.zero,
    this.timings = const LobbyTimings(),
    String instanceId = myId,
    int maxMembers = ProtocolConstants.maxMembersDefault,
  })  : backend = FakeBackend(
          capabilities: capabilities,
          permissionsResult: permissionsResult,
          permissionDelay: permissionDelay,
        ),
        identity = Identity(instanceId: instanceId, displayName: 'me'),
        log = LogBus() {
    orch = LobbyOrchestrator(
      backend: backend,
      identity: identity,
      log: log,
      timings: timings,
      maxMembers: maxMembers,
    );
  }

  final FakeBackend backend;
  final Identity identity;
  final LogBus log;
  final LobbyTimings timings;
  late final LobbyOrchestrator orch;

  /// This node's full browse window (base + deterministic jitter).
  Duration get window =>
      timings.browseWindow +
      Duration(
          milliseconds:
              identity.jitterMs(timings.browseJitterMax.inMilliseconds));

  LobbyBeacon beacon(String hostId,
          {String name = 'host', int members = 1, int? v, int maxMembers = 8}) =>
      LobbyBeacon(
        protocolVersion: v ?? ProtocolConstants.protocolVersion,
        hostInstanceId: hostId,
        hostName: name,
        members: members,
        maxMembers: maxMembers,
      );

  void found(FakeAsync async, String peerId, LobbyBeacon beacon,
      {DiscoverySource source = DiscoverySource.loopback}) {
    backend.emit(PeerFound(peerId: peerId, beacon: beacon, source: source));
    async.flushMicrotasks();
  }

  void connected(FakeAsync async, String peerId, {bool inbound = false}) {
    backend.emit(PeerConnected(peerId: peerId, inbound: inbound));
    async.flushMicrotasks();
  }

  void disconnected(FakeAsync async, String peerId, {String reason = 'test'}) {
    backend.emit(PeerDisconnected(peerId: peerId, reason: reason));
    async.flushMicrotasks();
  }

  void receive(FakeAsync async, String peerId, LobbyMessage msg) {
    backend.emit(DataReceived(peerId: peerId, bytes: msg.encode()));
    async.flushMicrotasks();
  }

  /// Messages this node sent to [peerId], decoded.
  List<LobbyMessage> sentTo(String peerId) => [
        for (final (id, bytes) in backend.sent)
          if (id == peerId) LobbyMessage.decode(bytes)!,
      ];

  LobbyMessage? lastSentTo(String peerId) {
    final msgs = sentTo(peerId);
    return msgs.isEmpty ? null : msgs.last;
  }

  void start(FakeAsync async) {
    orch.start();
    async.flushMicrotasks();
  }

  void startHosting(FakeAsync async) {
    orch.startHosting();
    async.flushMicrotasks();
  }

  void startJoining(FakeAsync async) {
    orch.startJoining();
    async.flushMicrotasks();
  }

  /// startJoining → beacon arrives → user picks it → CONNECTING.
  void reachManualConnecting(FakeAsync async,
      {String peerId = peerA, String hostId = hostIdA}) {
    startJoining(async);
    found(async, peerId, beacon(hostId));
    orch.joinLobby(hostId);
    async.flushMicrotasks();
  }

  /// Manual-join happy path to IN_LOBBY_AS_CLIENT.
  void reachManualClient(FakeAsync async,
      {String peerId = peerA, String hostId = hostIdA}) {
    reachManualConnecting(async, peerId: peerId, hostId: hostId);
    connected(async, peerId);
    receive(
        async,
        peerId,
        WelcomeMessage(lobbyId: hostId, roster: [
          RosterEntry(instanceId: hostId, displayName: 'host', isHost: true),
          RosterEntry(
              instanceId: identity.instanceId,
              displayName: 'me',
              isHost: false),
        ]));
  }

  /// start → discover a lobby → grace elapses → CONNECTING.
  void reachConnecting(FakeAsync async,
      {String peerId = peerA, String hostId = hostIdA}) {
    start(async);
    async.elapse(const Duration(milliseconds: 100));
    found(async, peerId, beacon(hostId));
    async.elapse(timings.discoveryGrace);
    async.flushMicrotasks();
  }

  /// Full happy path to IN_LOBBY_AS_CLIENT.
  void reachClient(FakeAsync async,
      {String peerId = peerA, String hostId = hostIdA}) {
    reachConnecting(async, peerId: peerId, hostId: hostId);
    connected(async, peerId);
    receive(
        async,
        peerId,
        WelcomeMessage(lobbyId: hostId, roster: [
          RosterEntry(instanceId: hostId, displayName: 'host', isHost: true),
          RosterEntry(
              instanceId: identity.instanceId,
              displayName: 'me',
              isHost: false),
        ]));
  }

  /// Browse window elapses with nothing visible → HOSTING.
  void reachHosting(FakeAsync async) {
    start(async);
    async.elapse(window + const Duration(milliseconds: 1));
    async.flushMicrotasks();
  }

  /// While HOSTING: inbound peer connects and completes its hello.
  void memberJoins(FakeAsync async, String peerId, String instanceId,
      {String name = 'guest'}) {
    connected(async, peerId, inbound: true);
    receive(async, peerId,
        HelloMessage(instanceId: instanceId, displayName: name));
  }
}

Uint8List garbage(List<int> data) => Uint8List.fromList(data);
