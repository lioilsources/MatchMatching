import '../../protocol/beacon.dart';

/// mDNS advertise/browse abstraction, so the LAN backend itself stays free
/// of Flutter plugin dependencies: the app injects the bonsoir-based
/// implementation; the headless CLI node runs UDP-only (mDNS needs platform
/// channels, which plain `dart run` has no host for).
abstract class MdnsStrategy {
  /// (Re)advertise; implementations restart the underlying broadcast when
  /// the beacon changes (TXT records are immutable in most APIs).
  Future<void> startAdvertising(LobbyBeacon beacon);

  Future<void> stopAdvertising();

  Future<void> startBrowsing({
    required void Function(LobbyBeacon beacon, String ip, int port) onFound,
    required void Function(String hostInstanceId) onLost,
  });

  Future<void> stopBrowsing();

  Future<void> dispose();
}
