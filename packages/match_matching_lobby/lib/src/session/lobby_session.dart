import 'dart:async';

import 'package:clock/clock.dart';

/// One chat line as shown in the lobby UI.
class ChatEntry {
  ChatEntry({
    required this.fromInstanceId,
    required this.fromName,
    required this.seq,
    required this.text,
    required this.receivedAt,
    required this.isLocal,
  });

  final String fromInstanceId;
  final String fromName;
  final int seq;
  final String text;
  final DateTime receivedAt;
  final bool isLocal;
}

/// Chat history + outgoing sequence numbering. Survives reconnects — the
/// history belongs to the node, not to one lobby membership.
class LobbyChat {
  final List<ChatEntry> entries = [];
  final _changes = StreamController<void>.broadcast();
  int _nextSeq = 1;

  Stream<void> get changes => _changes.stream;

  int takeSeq() => _nextSeq++;

  void add({
    required String fromInstanceId,
    required String fromName,
    required int seq,
    required String text,
    required bool isLocal,
  }) {
    entries.add(ChatEntry(
      fromInstanceId: fromInstanceId,
      fromName: fromName,
      seq: seq,
      text: text,
      receivedAt: clock.now(),
      isLocal: isLocal,
    ));
    _changes.add(null);
  }

  void dispose() => _changes.close();
}

/// Tracks outstanding pings per peer so pongs can be validated and timed.
/// RTT is computed from the echoed t0, so no cross-device clock sync needed.
class PingTracker {
  final Map<String, Map<int, int>> _outstanding = {};
  int _nextNonce = 1;

  /// Returns (nonce, t0Ms) for a new ping to [peerId].
  (int, int) issue(String peerId) {
    final nonce = _nextNonce++;
    final t0Ms = clock.now().millisecondsSinceEpoch;
    final perPeer = _outstanding.putIfAbsent(peerId, () => {});
    perPeer[nonce] = t0Ms;
    // Never let a peer that stops answering grow the map unboundedly.
    if (perPeer.length > 32) {
      perPeer.remove(perPeer.keys.first);
    }
    return (nonce, t0Ms);
  }

  /// Validates a pong; returns the RTT, or null for a nonce we never issued
  /// (stale pong after reconnect, or a confused peer).
  Duration? acceptPong(String peerId, int nonce) {
    final t0Ms = _outstanding[peerId]?.remove(nonce);
    if (t0Ms == null) return null;
    return Duration(
        milliseconds: clock.now().millisecondsSinceEpoch - t0Ms);
  }

  void forget(String peerId) => _outstanding.remove(peerId);

  void clear() => _outstanding.clear();
}
