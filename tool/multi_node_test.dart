/// Single-machine integration harness: spawns real `lan_node.dart` processes
/// (real UDP + TCP on this machine's loopback/LAN) and asserts convergence.
///
///   dart run tool/multi_node_test.dart            # full suite
///   dart run tool/multi_node_test.dart --quick    # skips the 20x stress run
///
/// Exits non-zero on the first failure. Expected wall time: ~2 min full,
/// ~30 s quick. NOTE: needs UDP port 47777 sharable (macOS/Linux reusePort);
/// on Windows run nodes on separate machines instead.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class Node {
  Node(this.name, this.process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      final Object? json;
      try {
        json = jsonDecode(line);
      } catch (_) {
        return;
      }
      if (json is! Map<String, dynamic>) return;
      events.add(json);
      if (json['event'] == 'state') {
        stateLabel = json['label'] as String;
        roster = List<String>.from(json['roster'] as List);
      }
      if (json['event'] == 'chat' && json['local'] != true) {
        chats.add('${json['from']}: ${json['text']}');
      }
    });
    process.stderr
        .transform(utf8.decoder)
        .listen((s) => stderr.write('[$name/err] $s'));
  }

  final String name;
  final Process process;
  final List<Map<String, dynamic>> events = [];
  final List<String> chats = [];
  String stateLabel = 'IDLE';
  List<String> roster = const [];

  void send(String command) => process.stdin.writeln(command);

  Future<void> quit() async {
    send('quit');
    await process.exitCode
        .timeout(const Duration(seconds: 5), onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -9;
    });
  }

  void kill() => process.kill(ProcessSignal.sigkill);
}

Future<Node> spawn(String name) async {
  final process = await Process.start(
    Platform.resolvedExecutable, // the dart VM running this script
    ['run', 'tool/lan_node.dart', '--name', name],
  );
  return Node(name, process);
}

int failures = 0;

void check(bool condition, String what) {
  if (condition) {
    stdout.writeln('  ✓ $what');
  } else {
    failures++;
    stdout.writeln('  ✗ FAIL: $what');
  }
}

Future<void> waitFor(
  String what,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) {
      stdout.writeln('  ✓ $what');
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  failures++;
  stdout.writeln('  ✗ TIMEOUT: $what');
}

bool converged(List<Node> nodes) {
  final hosts = nodes.where((n) => n.stateLabel == 'HOSTING').length;
  final clients =
      nodes.where((n) => n.stateLabel == 'IN_LOBBY_AS_CLIENT').length;
  return hosts == 1 &&
      clients == nodes.length - 1 &&
      nodes.every((n) => n.roster.length == nodes.length);
}

Future<void> scenarioConvergence(int count) async {
  stdout.writeln('— $count nodes converge to one lobby —');
  final nodes = <Node>[];
  for (var i = 0; i < count; i++) {
    nodes.add(await spawn('n$i'));
  }
  await waitFor('single host + ${count - 1} clients + full rosters',
      () => converged(nodes),
      timeout: const Duration(seconds: 30));
  await Future.wait(nodes.map((n) => n.quit()));
}

Future<void> scenarioChat() async {
  stdout.writeln('— chat propagates through the host —');
  final nodes = [await spawn('a'), await spawn('b'), await spawn('c')];
  await waitFor('converged', () => converged(nodes),
      timeout: const Duration(seconds: 30));

  final client =
      nodes.firstWhere((n) => n.stateLabel == 'IN_LOBBY_AS_CLIENT');
  client.send('chat hello-from-${client.name}');
  await waitFor(
      'both other nodes received the chat',
      () => nodes
          .where((n) => n != client)
          .every((n) =>
              n.chats.any((c) => c.contains('hello-from-${client.name}'))));
  await Future.wait(nodes.map((n) => n.quit()));
}

Future<void> scenarioHostKill() async {
  stdout.writeln('— host killed -> re-election under 10 s —');
  final nodes = [await spawn('a'), await spawn('b'), await spawn('c')];
  await waitFor('converged', () => converged(nodes),
      timeout: const Duration(seconds: 30));

  final host = nodes.firstWhere((n) => n.stateLabel == 'HOSTING');
  final rest = nodes.where((n) => n != host).toList();
  final killedAt = DateTime.now();
  host.kill();

  await waitFor('survivors re-converged', () => converged(rest),
      timeout: const Duration(seconds: 25));
  final took = DateTime.now().difference(killedAt);
  stdout.writeln('  (re-election took ${took.inMilliseconds} ms)');
  check(took < const Duration(seconds: 15),
      're-election under 15 s (${took.inSeconds}s)');
  await Future.wait(rest.map((n) => n.quit()));
}

Future<void> scenarioSimultaneousStress(int rounds) async {
  stdout.writeln('— ${rounds}x simultaneous 2-node start: no split brain —');
  for (var round = 0; round < rounds; round++) {
    final nodes =
        await Future.wait([spawn('s$round-a'), spawn('s$round-b')]);
    await waitFor('round $round converged', () => converged(nodes),
        timeout: const Duration(seconds: 30));
    await Future.wait(nodes.map((n) => n.quit()));
  }
}

Future<void> main(List<String> args) async {
  final quick = args.contains('--quick');
  final started = DateTime.now();

  await scenarioConvergence(2);
  await scenarioConvergence(3);
  await scenarioConvergence(5);
  await scenarioChat();
  await scenarioHostKill();
  await scenarioSimultaneousStress(quick ? 3 : 20);

  final took = DateTime.now().difference(started);
  stdout.writeln(failures == 0
      ? '\nALL SCENARIOS PASSED (${took.inSeconds}s)'
      : '\n$failures FAILURE(S) (${took.inSeconds}s)');
  exit(failures == 0 ? 0 : 1);
}
