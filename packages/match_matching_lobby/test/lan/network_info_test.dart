import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/backend/lan/network_info.dart';

void main() {
  test('mobile data is never taken for the local network', () {
    for (final name in ['pdp_ip0', 'rmnet_data1', 'ccmni0']) {
      expect(isCellular(name), isTrue, reason: name);
    }
    for (final name in ['en0', 'wlan0', 'eth0', 'ap0', 'bridge100', 'swlan0']) {
      expect(isCellular(name), isFalse, reason: name);
    }
  });
}
