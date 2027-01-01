import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/match_matching_lobby.dart';
import 'package:match_matching_lobby/src/backend/backend_event.dart';
import 'package:match_matching_lobby/src/backend/fake_backend.dart';

const _host = 'aaaaaaaa-0000-4000-8000-00000000000a';

class _Named extends FakeBackend {
  _Named(this.name, {super.capabilities});

  @override
  final String name;
}

LobbyBeacon _beacon({int members = 1}) =>
    LobbyBeacon(hostInstanceId: _host, hostName: 'h', members: members);

void main() {
  late _Named lan, direct;
  late CompositeBackend both;
  late List<BackendEvent> got;

  setUp(() {
    lan = _Named('lan');
    direct = _Named('direct',
        capabilities: const BackendCapabilities(
            keepBrowsingUntilConnected: true,
            canDisconnectIndividualPeers: false,
            maxSessionMembers: 8));
    both = CompositeBackend(children: [lan, direct], log: LogBus());
    got = [];
    both.events.listen(got.add);
  });

  Future<void> emit(FakeBackend b, BackendEvent e) async {
    b.emit(e);
    await pumpEventQueue();
  }

  Future<void> foundOnBoth() async {
    await emit(direct,
        PeerFound(peerId: 'mc', beacon: _beacon(), source: DiscoverySource.native));
    await emit(lan,
        PeerFound(peerId: 'ip', beacon: _beacon(), source: DiscoverySource.mdns));
  }

  test('a host on two paths keeps one id while paths come and go', () async {
    await foundOnBoth();
    final ids = got.whereType<PeerFound>().map((e) => e.peerId).toSet();
    expect(ids, hasLength(1));
    await emit(lan,
        const PeerLost(peerId: 'ip', source: DiscoverySource.mdns));
    final lost = got.whereType<PeerLost>().single;
    expect(lost.peerId, ids.single);
    expect(lost.source, DiscoverySource.mdns);
    await both.connect(ids.single);
    expect(lan.connectCalls, isEmpty);
    expect(direct.connectCalls, ['mc']);
  });

  test('connects over the preferred path, then over the next one', () async {
    await foundOnBoth();
    final id = got.whereType<PeerFound>().first.peerId;
    await both.connect(id);
    expect(lan.connectCalls, ['ip']);
    await both.connect(id); // the orchestrator retries
    expect(direct.connectCalls, ['mc']);

    got.clear();
    await emit(lan,
        const BackendErrorEvent(operation: 'connect', message: 'late'));
    expect((got.single as BackendErrorEvent).operation, isNot('connect'),
        reason: 'the abandoned path must not abort the one in use');

    await emit(direct, const PeerConnected(peerId: 'mc'));
    expect((got.last as PeerConnected).peerId, id);
    await both.sendTo(id, Uint8List(3));
    expect(direct.sent.single.$1, 'mc');
    expect(lan.sent, isEmpty);
  });

  test('a path that worked and dropped is tried first again', () async {
    await foundOnBoth();
    final id = got.whereType<PeerFound>().first.peerId;
    await both.connect(id);
    await emit(lan, const PeerConnected(peerId: 'ip'));
    await emit(lan, const PeerDisconnected(peerId: 'ip'));
    expect((got.last as PeerDisconnected).peerId, id);
    await both.connect(id);
    expect(lan.connectCalls, ['ip', 'ip']);
    expect(direct.connectCalls, isEmpty);
  });

  test('guests of a host are kept apart by transport', () async {
    await emit(lan, const PeerConnected(peerId: 'x', inbound: true));
    await emit(direct, const PeerConnected(peerId: 'x'));
    final ids = got.cast<PeerConnected>().map((e) => e.peerId).toList();
    expect(ids.toSet(), hasLength(2));
    expect(got.cast<PeerConnected>().every((e) => e.inbound), isTrue);
    await both.sendTo(ids[1], Uint8List(1));
    expect(direct.sent, hasLength(1));
    expect(lan.sent, isEmpty);
    await emit(direct, DataReceived(peerId: 'x', bytes: Uint8List(2)));
    expect((got.last as DataReceived).peerId, ids[1]);
  });

  test('a transport refused its permissions is left out, the rest works',
      () async {
    expect(both.capabilities.maxSessionMembers, 8);
    expect(both.capabilities.canDisconnectIndividualPeers, isFalse);
    direct.permissionsResult = false;
    expect(await both.ensurePermissions(), isTrue);
    expect(both.unavailable.keys, ['direct']);
    expect(both.capabilities.maxSessionMembers, isNull);
    await both.startBrowsing();
    expect(lan.browsing, isTrue);
    expect(direct.browsing, isFalse);

    lan.permissionsResult = false;
    expect(await both.ensurePermissions(), isFalse);
  });

  // The whole state machine on top: one host serves a guest on the "Wi-Fi"
  // and a guest that only has the direct link.
  test('guests on different transports meet in one lobby', () {
    fakeAsync((async) {
      final wifi = LoopbackHub(), radio = LoopbackHub();
      LobbyOrchestrator node(String id, List<LobbyBackend> children) {
        final log = LogBus(nodeLabel: id);
        return LobbyOrchestrator(
          backend: CompositeBackend(children: children, log: log),
          identity: Identity(instanceId: id, displayName: id),
          log: log,
          lobbyKey: 'game',
        );
      }

      // Both are loopbacks by name, so give each its own composite slot.
      final host = node(_host, [
        _Renamed('lan', LoopbackBackend(wifi)),
        _Renamed('direct', LoopbackBackend(radio)),
      ]);
      final a = node('bbbbbbbb-1', [_Renamed('lan', LoopbackBackend(wifi))]);
      final b = node('cccccccc-1', [_Renamed('direct', LoopbackBackend(radio))]);
      host.startHosting();
      a.startJoining();
      b.startJoining();
      async.elapse(const Duration(seconds: 1));
      a.joinLobby(_host);
      b.joinLobby(_host);
      async.elapse(const Duration(seconds: 1));
      expect(host.roster, hasLength(3));
      expect(a.roster, hasLength(3));
      expect(b.roster, hasLength(3));

      final atB = <AppBytes>[];
      b.appBytes.listen(atB.add);
      final payload = Uint8List.fromList([0, 123, 255]);
      expect(host.sendAppBytes(payload, toInstanceId: 'cccccccc-1'), isTrue);
      async.elapse(const Duration(seconds: 1));
      expect(atB.single.bytes, payload);
      expect(atB.single.fromInstanceId, _host);

      a.stop();
      async.elapse(const Duration(seconds: 1));
      expect(host.roster, hasLength(2));
      host.dispose();
      a.dispose();
      b.dispose();
      async.elapse(const Duration(seconds: 1));
    });
  });
}

class _Renamed implements LobbyBackend {
  _Renamed(this.name, this._b);

  @override
  final String name;
  final LobbyBackend _b;

  @override
  BackendCapabilities get capabilities => _b.capabilities;
  @override
  Stream<BackendEvent> get events => _b.events;
  @override
  Future<bool> ensurePermissions() => _b.ensurePermissions();
  @override
  Future<void> initialize(Identity identity) => _b.initialize(identity);
  @override
  Future<void> startAdvertising(LobbyBeacon beacon) =>
      _b.startAdvertising(beacon);
  @override
  Future<void> stopAdvertising() => _b.stopAdvertising();
  @override
  Future<void> startBrowsing() => _b.startBrowsing();
  @override
  Future<void> stopBrowsing() => _b.stopBrowsing();
  @override
  Future<void> connect(String peerId) => _b.connect(peerId);
  @override
  Future<void> disconnect(String peerId) => _b.disconnect(peerId);
  @override
  Future<void> sendTo(String peerId, Uint8List bytes) =>
      _b.sendTo(peerId, bytes);
  @override
  Future<void> stopAll() => _b.stopAll();
  @override
  Future<void> dispose() => _b.dispose();
}
