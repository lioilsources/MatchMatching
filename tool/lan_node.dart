/// Headless lobby node for single-machine multi-process testing:
///
///   dart run tool/lan_node.dart --name alice
///
/// Runs the full orchestrator on the real LAN backend (UDP discovery + TCP;
/// mDNS is app-only — it needs Flutter platform channels) and speaks
/// JSON-lines on stdout so a harness can assert on it:
///
///   {"event":"state","label":"HOSTING","roster":["alice"]}
///   {"event":"log","category":"discovery","text":"..."}
///   {"event":"chat","from":"bob","text":"hi"}
///
/// stdin commands: `chat <text>`, `stop`, `quit`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:match_matching/src/backend/lan/lan_backend.dart';
import 'package:match_matching/src/core/identity.dart';
import 'package:match_matching/src/core/log/log_bus.dart';
import 'package:match_matching/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching/src/protocol/constants.dart';

void emit(Map<String, dynamic> json) => stdout.writeln(jsonEncode(json));

Future<void> main(List<String> args) async {
  var name = 'node-$pid';
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == '--name') name = args[i + 1];
  }

  final log = LogBus();
  final identity = Identity.generate(displayName: name);
  final backend = LanBackend(log: log);
  final orchestrator = LobbyOrchestrator(
    backend: backend,
    identity: identity,
    log: log,
    timings: const LobbyTimings(),
  );

  log.stream.listen((entry) => emit({
        'event': 'log',
        'category': entry.category.name,
        'severity': entry.severity.name,
        'text': entry.text,
      }));

  orchestrator.states.listen((state) => emit({
        'event': 'state',
        'label': state.label,
        'roster': [for (final e in state.roster) e.displayName],
      }));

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

  emit({'event': 'ready', 'name': name, 'instanceId': identity.instanceId});
  unawaited(orchestrator.start());

  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) async {
    if (line.startsWith('chat ')) {
      orchestrator.sendChat(line.substring(5));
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
