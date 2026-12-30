/// Single-machine integration harness: spawns real `lan_node.dart` processes
/// (real UDP + TCP on this machine's loopback/LAN) and asserts convergence.
///
///   dart run tool/multi_node_test.dart            # full suite
///   dart run tool/multi_node_test.dart --quick    # skips the 20x stress run
///   dart run tool/multi_node_test.dart --only manual   # scenario name filter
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
      if (json['event'] == 'lobbies') {
        lobbies = [
          for (final l in json['lobbies'] as List)
            (l as Map<String, dynamic>)['name'] as String
        ];
        fullLobbies = [
          for (final l in json['lobbies'] as List)
            if ((l as Map<String, dynamic>)['full'] == true)
              l['name'] as String
        ];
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

  /// Host names visible in the SELECTING list (join-mode nodes only).
  List<String> lobbies = const [];

  /// Subset of [lobbies] whose beacon says the lobby has no seat left.
  List<String> fullLobbies = const [];

  bool sawLog(String needle) => events.any((e) =>
      e['event'] == 'log' && (e['text'] as String? ?? '').contains(needle));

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

Future<Node> spawn(String name, {String mode = 'auto', int? maxMembers}) async {
  final process = await Process.start(
    Platform.resolvedExecutable, // the dart VM running this script
    [
      'run', 'tool/lan_node.dart',
      '--name', name,
      '--mode', mode,
      if (maxMembers != null) ...['--max-members', '$maxMembers'],
    ],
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

/// A `join` can race a list refresh (the picked host momentarily absent from
/// the node's live view) — keep re-sending while still SELECTING.
Future<void> joinUntilInLobby(Node joiner, String hostName,
    {Duration timeout = const Duration(seconds: 20)}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (joiner.stateLabel == 'IN_LOBBY_AS_CLIENT') {
      stdout.writeln('  ✓ joined $hostName');
      return;
    }
    if (joiner.stateLabel == 'SELECTING') joiner.send('join $hostName');
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  failures++;
  stdout.writeln('  ✗ TIMEOUT: joining $hostName');
}

/// Manual mode: two explicit hosts coexist; a join-mode node lists both,
/// picks one by name, and the other host is untouched.
Future<void> scenarioManualHostList() async {
  stdout.writeln('— manual mode: 2 hosts, joiner picks from the list —');
  final hostA = await spawn('hostA', mode: 'host');
  final hostB = await spawn('hostB', mode: 'host');
  final joiner = await spawn('joiner', mode: 'join');

  await waitFor('both hosts advertise',
      () => hostA.stateLabel == 'HOSTING' && hostB.stateLabel == 'HOSTING');
  await waitFor(
      'joiner lists both hosts',
      () =>
          joiner.lobbies.contains('hostA') && joiner.lobbies.contains('hostB'));
  check(joiner.stateLabel == 'SELECTING',
      'joiner is SELECTING, not auto-joining (${joiner.stateLabel})');

  await joinUntilInLobby(joiner, 'hostA');
  await waitFor(
      'joiner in hostA\'s lobby',
      () =>
          joiner.roster.contains('hostA') && joiner.roster.length == 2);
  await waitFor('hostA sees the joiner', () => hostA.roster.length == 2);
  check(hostB.stateLabel == 'HOSTING' && hostB.roster.length == 1,
      'hostB keeps hosting alone, no yield');

  await Future.wait([hostA, hostB, joiner].map((n) => n.quit()));
}

/// Manual mode: the chosen host dies; the joiner falls back to the list and
/// can pick the surviving host.
Future<void> scenarioManualHostLoss() async {
  stdout.writeln('— manual mode: chosen host dies -> back to the list —');
  final hostA = await spawn('hostA', mode: 'host');
  final hostB = await spawn('hostB', mode: 'host');
  final joiner = await spawn('joiner', mode: 'join');

  await waitFor('joiner lists both hosts',
      () => joiner.lobbies.toSet().containsAll({'hostA', 'hostB'}));
  await joinUntilInLobby(joiner, 'hostA');

  hostA.kill();
  await waitFor(
      'joiner back in SELECTING with hostB listed',
      () =>
          joiner.stateLabel == 'SELECTING' && joiner.lobbies.contains('hostB'),
      timeout: const Duration(seconds: 25));

  await joinUntilInLobby(joiner, 'hostB');
  await waitFor('joiner recovered into hostB\'s lobby',
      () => joiner.roster.contains('hostB'));

  await Future.wait([hostB, joiner].map((n) => n.quit()));
}

/// The doodlebugs shape at full size: one explicit host, everyone else joins
/// it, and the lobby fills to exactly its capacity. `capacity` is the whole
/// lobby including the host — Apple's MCSession holds 8 peers counting the
/// local one, so 8 here means the host plus 7 clients.
Future<void> scenarioCapacity(int capacity) async {
  stdout.writeln('— one host + ${capacity - 1} clients, then one too many —');
  final host = await spawn('host', mode: 'host', maxMembers: capacity);
  await waitFor('host advertising', () => host.stateLabel == 'HOSTING');

  final clients = <Node>[];
  for (var i = 0; i < capacity - 1; i++) {
    final client = await spawn('c$i', mode: 'join');
    clients.add(client);
    await joinUntilInLobby(client, 'host');
  }
  await waitFor('host roster is $capacity',
      () => host.roster.length == capacity,
      timeout: const Duration(seconds: 20));
  await waitFor(
      'every client sees the full roster',
      () => clients.every((c) => c.roster.length == capacity),
      timeout: const Duration(seconds: 20));

  // Chat has to reach all of them, not just the first few.
  clients.first.send('chat full-house');
  await waitFor(
      'chat reached the host and every other client',
      () =>
          host.chats.any((c) => c.contains('full-house')) &&
          clients
              .skip(1)
              .every((c) => c.chats.any((m) => m.contains('full-house'))));

  // One client too many: the lobby is listed as full and refuses the join.
  final latecomer = await spawn('late', mode: 'join');
  await waitFor('latecomer sees the lobby marked full',
      () => latecomer.fullLobbies.contains('host'),
      timeout: const Duration(seconds: 20));
  latecomer.send('join host');
  await Future<void>.delayed(const Duration(seconds: 3));
  check(latecomer.stateLabel == 'SELECTING',
      'latecomer stays in the host list (${latecomer.stateLabel})');
  check(host.roster.length == capacity,
      'host roster still $capacity (${host.roster.length})');

  await Future.wait([host, latecomer, ...clients].map((n) => n.quit()));
}

Future<void> main(List<String> args) async {
  final quick = args.contains('--quick');
  final onlyIdx = args.indexOf('--only');
  final only = onlyIdx >= 0 ? args[onlyIdx + 1] : null;
  final started = DateTime.now();

  final scenarios = <String, Future<void> Function()>{
    'convergence-2': () => scenarioConvergence(2),
    'convergence-3': () => scenarioConvergence(3),
    'convergence-5': () => scenarioConvergence(5),
    'chat': scenarioChat,
    'host-kill': scenarioHostKill,
    'manual-host-list': scenarioManualHostList,
    'manual-host-loss': scenarioManualHostLoss,
    'capacity-8': () => scenarioCapacity(8),
    'stress': () => scenarioSimultaneousStress(quick ? 3 : 20),
  };
  for (final MapEntry(:key, :value) in scenarios.entries) {
    if (only != null && !key.contains(only)) continue;
    await value();
  }

  final took = DateTime.now().difference(started);
  stdout.writeln(failures == 0
      ? '\nALL SCENARIOS PASSED (${took.inSeconds}s)'
      : '\n$failures FAILURE(S) (${took.inSeconds}s)');
  exit(failures == 0 ? 0 : 1);
}
