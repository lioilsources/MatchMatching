import 'dart:async';

/// Well-known counter names, so UI and tests don't scatter string literals.
class CounterNames {
  CounterNames._();

  static const beaconsSent = 'beaconsSent';

  /// Prefix; the delivery path (loopback/broadcast/directed/multicast) is
  /// appended, so the panel shows which paths this network actually carries.
  static const beaconsSentVia = 'beaconsSent.';
  static const beaconsReceived = 'beaconsReceived';

  /// A beacon path went dark (socket unwritable — no route, VPN, isolation).
  static const beaconPathFailures = 'beaconPathFailures';
  static const peersFoundUdpLoopback = 'peersFound.udp-loopback';
  static const peersFoundUdpBroadcast = 'peersFound.udp-broadcast';
  static const peersFoundUdpMulticast = 'peersFound.udp-multicast';
  static const peersFoundMdns = 'peersFound.mdns';
  static const peersFoundNative = 'peersFound.native';
  static const peersFoundLoopback = 'peersFound.loopback';
  static const connectAttempts = 'connectAttempts';
  static const connectRetries = 'connectRetries';
  static const connectFailures = 'connectFailures';
  static const handshakeRejects = 'handshakeRejects';
  static const handshakeTimeouts = 'handshakeTimeouts';
  static const reconnects = 'reconnects';
  static const splitBrainYields = 'splitBrainYields';
  static const hostElections = 'hostElections';
  static const membersJoined = 'membersJoined';
  static const membersLeft = 'membersLeft';
  static const peerTimeouts = 'peerTimeouts';
  static const msgsIn = 'msgsIn';
  static const msgsOut = 'msgsOut';
  static const decodeErrors = 'decodeErrors';
  static const backendErrors = 'backendErrors';
}

class RttStats {
  int count = 0;
  Duration min = Duration.zero;
  Duration max = Duration.zero;
  Duration last = Duration.zero;
  Duration _total = Duration.zero;

  Duration get mean => count == 0 ? Duration.zero : _total ~/ count;

  void record(Duration rtt) {
    last = rtt;
    _total += rtt;
    if (count == 0 || rtt < min) min = rtt;
    if (rtt > max) max = rtt;
    count++;
  }

  @override
  String toString() => count == 0
      ? '-'
      : 'last ${last.inMilliseconds}ms · avg ${mean.inMilliseconds}ms '
          '· min ${min.inMilliseconds}ms · max ${max.inMilliseconds}ms '
          '(n=$count)';
}

/// Named integer counters + per-peer RTT stats, with a change stream for UI.
class Counters {
  final Map<String, int> _values = {};
  final Map<String, RttStats> _rtt = {};
  final _changes = StreamController<void>.broadcast();

  Stream<void> get changes => _changes.stream;
  Map<String, int> get values => Map.unmodifiable(_values);
  Map<String, RttStats> get rttByPeer => Map.unmodifiable(_rtt);

  int operator [](String name) => _values[name] ?? 0;

  void inc(String name, [int by = 1]) {
    _values[name] = (_values[name] ?? 0) + by;
    _changes.add(null);
  }

  void recordRtt(String peerLabel, Duration rtt) {
    _rtt.putIfAbsent(peerLabel, RttStats.new).record(rtt);
    _changes.add(null);
  }

  void reset() {
    _values.clear();
    _rtt.clear();
    _changes.add(null);
  }

  Map<String, dynamic> toJson() => {
        'counters': _values,
        'rtt': _rtt.map((k, v) => MapEntry(k, {
              'count': v.count,
              'lastMs': v.last.inMilliseconds,
              'meanMs': v.mean.inMilliseconds,
              'minMs': v.min.inMilliseconds,
              'maxMs': v.max.inMilliseconds,
            })),
      };

  void dispose() => _changes.close();
}
