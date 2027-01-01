import 'dart:io';

/// Best-effort primary IPv4 of this machine: walks interfaces, prefers
/// Wi-Fi/Ethernet-looking names (en*/wlan*/eth*), skips loopback/link-local.
/// (Ported from Kiran's _getLocalIp; dart:io exposes no netmask, so the
/// broadcast address below assumes /24 — the limited broadcast and multicast
/// sends cover the exotic-subnet cases, e.g. phone hotspots.)
Future<InternetAddress?> primaryLocalIpv4() async {
  try {
    final interfaces = [
      for (final i in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      ))
        if (!isCellular(i.name)) i,
    ];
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

/// Mobile data (iOS, Qualcomm, MediaTek): no other player lives there, and a
/// phone off the Wi-Fi would send its beacons to the carrier.
bool isCellular(String interface) => RegExp(r'^(pdp_ip|rmnet|ccmni)')
    .hasMatch(interface.toLowerCase());

/// Subnet-directed broadcast address assuming /24 (see note above).
InternetAddress directedBroadcastFor(InternetAddress local) {
  final parts = local.address.split('.');
  return InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255');
}
