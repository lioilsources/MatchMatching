/// Prints the wire-format examples embedded in docs/PROTOCOL.md §8.
library;

// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:match_matching_lobby/src/protocol/framing.dart';
import 'package:match_matching_lobby/src/protocol/messages.dart';
import 'package:match_matching_lobby/src/protocol/beacon.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');

void main() {
  const ping = PingMessage(nonce: 1, t0Ms: 1700000000000);
  final payload = ping.encode();
  print('ping json: ${utf8.decode(payload)}');
  print('ping framed (${payload.length}B payload):');
  print(hex(frameMessage(payload)));
  const beacon = LobbyBeacon(
    hostInstanceId: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
    hostName: 'alice', tcpPort: 47778, members: 2);
  print('beacon: ${utf8.decode(beacon.encode())}');
  const hello = HelloMessage(
    instanceId: 'bbbbbbbb-cccc-4ddd-8eee-ffffffffffff', displayName: 'bob');
  print('hello: ${utf8.decode(hello.encode())}');
}
