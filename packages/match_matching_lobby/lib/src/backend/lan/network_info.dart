import 'dart:io';

/// Best-effort primary IPv4 of this machine: walks interfaces, prefers
/// Wi-Fi/Ethernet-looking names (en*/wlan*/eth*), skips loopback/link-local.
/// (Ported from Kiran's _getLocalIp; dart:io exposes no netmask, so the
/// broadcast address below assumes /24 — the limited broadcast and multicast
/// sends cover the exotic-subnet cases, e.g. phone hotspots.)
Future<InternetAddress?> primaryLocalIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
    );
    if (interfaces.isEmpty) return null;
    for (final prefix in ['en', 'wlan', 'eth', 'wl']) {
      for (final iface in interfaces) {
        if (iface.name.toLowerCase().startsWith(prefix) &&
            iface.addresses.isNotEmpty) {
          return iface.addresses.first;
        }
      }
    }
    return interfaces.first.addresses.first;
  } catch (_) {
    return null;
  }
}

/// Subnet-directed broadcast address assuming /24 (see note above).
InternetAddress directedBroadcastFor(InternetAddress local) {
  final parts = local.address.split('.');
  return InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255');
}
