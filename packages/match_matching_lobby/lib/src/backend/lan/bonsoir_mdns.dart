import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

import '../../core/log/log_bus.dart';
import '../../core/log/log_entry.dart';
import '../../protocol/beacon.dart';
import '../../protocol/constants.dart' as proto;
import 'mdns_strategy.dart';

/// mDNS via the bonsoir plugin (Android NSD / Apple NetService / Windows
/// dnssd / Linux avahi). Beacon fields travel in the TXT record; the SRV
/// port carries the host's TCP session port.
///
/// TXT keys are kept ≤9 chars per RFC 6763 guidance.
class BonsoirMdns implements MdnsStrategy {
  BonsoirMdns({required this.log});

  final LogBus log;

  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _discoverySub;
  void Function(LobbyBeacon beacon, String ip, int port)? _onFound;
  void Function(String hostInstanceId)? _onLost;

  /// bonsoir service name -> hostInstanceId, so Lost events (which may
  /// arrive unresolved) can still be attributed.
  final Map<String, String> _nameToHost = {};

  static BonsoirService _serviceFor(LobbyBeacon beacon) => BonsoirService(
        // Unique-ish, human-readable on scanners; conflicts get renamed by
        // the OS, which is fine — identity lives in the TXT record.
        name: '${beacon.hostName}-${beacon.hostInstanceId.substring(0, 8)}',
        type: proto.ProtocolConstants.mdnsServiceType,
        port: beacon.tcpPort,
        attributes: {
          'id': beacon.hostInstanceId,
          'name': beacon.hostName,
          'v': '${beacon.protocolVersion}',
          'members': '${beacon.members}',
          'max': '${beacon.maxMembers}',
          if (beacon.lobbyKey.isNotEmpty) 'key': beacon.lobbyKey,
          if (beacon.appVersion != 0) 'av': '${beacon.appVersion}',
          if (beacon.locked) 'locked': '1',
        },
      );

  /// Phones usually resolve to a link-local IPv6 first; the "ip:port" peer id
  /// and the TCP server are IPv4 only.
  static String? firstIpv4(List<String> addresses) {
    for (final a in addresses) {
      if (InternetAddress.tryParse(a)?.type == InternetAddressType.IPv4) {
        return a;
      }
    }
    return null;
  }

  static LobbyBeacon? _beaconFrom(BonsoirService service) {
    final attrs = service.attributes;
    final id = attrs['id'];
    if (id == null || id.isEmpty) return null; // not one of ours
    return LobbyBeacon(
      protocolVersion: int.tryParse(attrs['v'] ?? '') ?? 0,
      hostInstanceId: id,
      hostName: attrs['name'] ?? '?',
      tcpPort: service.port,
      members: int.tryParse(attrs['members'] ?? '') ?? 1,
      maxMembers: int.tryParse(attrs['max'] ?? '') ??
          proto.ProtocolConstants.maxMembersDefault,
      lobbyKey: attrs['key'] ?? '',
      appVersion: int.tryParse(attrs['av'] ?? '') ?? 0,
      locked: attrs['locked'] == '1',
    );
  }

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) async {
    // TXT records are effectively immutable through bonsoir: restart the
    // broadcast whenever the beacon changes (member count updates).
    await stopAdvertising();
    final broadcast = BonsoirBroadcast(service: _serviceFor(beacon));
    _broadcast = broadcast;
    await broadcast.initialize();
    await broadcast.start();
    log.discovery('mDNS advertising ${broadcast.service.name} '
        'on ${proto.ProtocolConstants.mdnsServiceType}:${beacon.tcpPort}');
  }

  @override
  Future<void> stopAdvertising() async {
    final broadcast = _broadcast;
    _broadcast = null;
    if (broadcast != null && !broadcast.isStopped) {
      await broadcast.stop();
    }
  }

  @override
  Future<void> startBrowsing({
    required void Function(LobbyBeacon beacon, String ip, int port) onFound,
    required void Function(String hostInstanceId) onLost,
  }) async {
    _onFound = onFound;
    _onLost = onLost;
    if (_discovery != null) return;
    final discovery =
        BonsoirDiscovery(type: proto.ProtocolConstants.mdnsServiceType);
    _discovery = discovery;
    await discovery.initialize();
    _discoverySub = discovery.eventStream!.listen(_onEvent);
    await discovery.start();
    log.discovery(
        'mDNS browsing ${proto.ProtocolConstants.mdnsServiceType}');
  }

  void _onEvent(BonsoirDiscoveryEvent event) {
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent(:final service):
        log.native('mDNS found "${service.name}" — resolving');
        service.resolve(_discovery!.serviceResolver);
      case BonsoirDiscoveryServiceResolvedEvent(:final service) ||
            BonsoirDiscoveryServiceUpdatedEvent(:final service):
        final beacon = _beaconFrom(service);
        if (beacon == null) {
          log.native('mDNS "${service.name}" has no lobby TXT — ignored');
          return;
        }
        final ip = firstIpv4(service.hostAddresses);
        if (ip == null) {
          log.warn(LogCategory.native,
              'mDNS "${service.name}" resolved without an IPv4 address');
          return;
        }
        _nameToHost[service.name] = beacon.hostInstanceId;
        log.native('mDNS resolved "${service.name}" -> $ip:${service.port}');
        _onFound?.call(beacon, ip, service.port);
      case BonsoirDiscoveryServiceLostEvent(:final service):
        log.native('mDNS lost "${service.name}"');
        final hostId = _nameToHost.remove(service.name);
        if (hostId != null) _onLost?.call(hostId);
      case BonsoirDiscoveryServiceResolveFailedEvent():
        log.warn(LogCategory.native, 'mDNS resolve failed');
      default:
        break;
    }
  }

  @override
  Future<void> stopBrowsing() async {
    final discovery = _discovery;
    _discovery = null;
    await _discoverySub?.cancel();
    _discoverySub = null;
    _nameToHost.clear();
    if (discovery != null && !discovery.isStopped) {
      await discovery.stop();
    }
  }

  @override
  Future<void> dispose() async {
    await stopAdvertising();
    await stopBrowsing();
  }
}
