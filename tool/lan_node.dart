/// Headless lobby node for single-machine multi-process testing:
///
///   dart run tool/lan_node.dart --name alice [--mode auto|host|join]
///                                [--max-members 8]
///
/// Runs the full orchestrator on the real LAN backend (UDP discovery + TCP;
/// mDNS is app-only — it needs Flutter platform channels) and speaks
/// JSON-lines on stdout so a harness can assert on it:
///
///   {"event":"state","label":"HOSTING","roster":["alice"]}
///   {"event":"lobbies","lobbies":[{"id":"…","name":"alice","members":1,"max":8}]}
///   {"event":"log","category":"discovery","text":"..."}
///   {"event":"chat","from":"bob","text":"hi"}
///
/// stdin commands: `chat <text>`, `join <hostInstanceId|hostName>` (mode
/// join, while SELECTING), `stop`, `quit`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:match_matching_lobby/src/backend/lan/lan_backend.dart';
import 'package:match_matching_lobby/src/core/identity.dart';
import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'package:match_matching_lobby/src/protocol/constants.dart';

void emit(Map<String, dynamic> json) => stdout.writeln(jsonEncode(json));

Future<void> main(List<String> args) async {
  var name = 'node-$pid';
  var mode = LobbyMode.auto;
  var maxMembers = ProtocolConstants.maxMembersDefault;
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == '--name') name = args[i + 1];
    if (args[i] == '--mode') {
      mode = LobbyMode.values.firstWhere((m) => m.name == args[i + 1]);
    }
    if (args[i] == '--max-members') {
      maxMembers = int.parse(args[i + 1]);
    }
  }

  final log = LogBus();
  final identity = Identity.generate(displayName: name);
  final backend = LanBackend(log: log);
  final orchestrator = LobbyOrchestrator(
    backend: backend,
    identity: identity,
    log: log,
    timings: const LobbyTimings(),
    maxMembers: maxMembers,
  );

  log.stream.listen((entry) => emit({
        'event': 'log',
        'category': entry.category.name,
        'severity': entry.severity.name,
        'text': entry.text,
      }));

  orchestrator.states.listen((state) {
    emit({
      'event': 'state',
      'label': state.label,
      'roster': [for (final e in state.roster) e.displayName],
    });
    if (state is LobbySelecting) {
      emit({
        'event': 'lobbies',
        'lobbies': [
          for (final l in state.lobbies)
            {
              'id': l.hostInstanceId,
              'name': l.beacon.hostName,
              'members': l.beacon.members,
              'max': l.beacon.maxMembers,
              'full': l.beacon.isFull,
            }
        ],
      });
    }
  });

  orchestrator.chat.changes.listen((_) {
    final last = orchestrator.chat.entries.last;
    emit({
      'event': 'chat',
      'from': last.fromName,
      'seq': last.seq,
      'text': last.text,
      'local': last.isLocal,
    });
  });

  emit({
    'event': 'ready',
    'name': name,
    'instanceId': identity.instanceId,
    'capacity': orchestrator.capacity,
  });
  unawaited(switch (mode) {
    LobbyMode.auto => orchestrator.start(),
    LobbyMode.host => orchestrator.startHosting(),
    LobbyMode.join => orchestrator.startJoining(),
  });

  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) async {
    if (line.startsWith('chat ')) {
      orchestrator.sendChat(line.substring(5));
    } else if (line.startsWith('join ')) {
      final target = line.substring(5).trim();
      final match = orchestrator.visibleLobbies.where(
          (l) => l.hostInstanceId == target || l.beacon.hostName == target);
      if (match.isEmpty) {
        emit({'event': 'join-miss', 'target': target});
      } else {
        orchestrator.joinLobby(match.first.hostInstanceId);
      }
    } else if (line == 'stop') {
      await orchestrator.stop();
    } else if (line == 'quit') {
      await orchestrator.stop();
      await orchestrator.dispose();
      exit(0);
    }
  }, onDone: () async {
    await orchestrator.stop();
    await orchestrator.dispose();
    exit(0);
  });
}
