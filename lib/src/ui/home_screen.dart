import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';
import 'counters_panel.dart';
import 'lobby_panel.dart';
import 'log_panel.dart';
import 'playground_node.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _nameController = TextEditingController(text: _defaultName());

  /// iOS reports every device as "localhost"; the platform name says more.
  static String _defaultName() {
    final host = Platform.localHostname.split('.').first;
    return host == 'localhost' ? Platform.operatingSystem : host;
  }

  late List<BackendChoice> _choices;
  late BackendChoice _choice;
  PlaygroundNode? _node;
  final List<PlaygroundNode> _bots = [];
  StreamSubscription<LobbyState>? _stateSub;

  @override
  void initState() {
    super.initState();
    _choices = availableBackends();
    _choice = _choices.first;
  }

  bool get _running => _node != null;

  Future<void> _start(LobbyMode mode) async {
    final node = PlaygroundNode(
      displayName: _nameController.text.trim().isEmpty
          ? 'anon'
          : _nameController.text.trim(),
      choice: _choice,
    );
    setState(() => _node = node);
    _stateSub = node.orchestrator.states.listen((_) {
      if (mounted) setState(() {});
    });
    await switch (mode) {
      LobbyMode.auto => node.orchestrator.start(),
      LobbyMode.host => node.orchestrator.startHosting(),
      LobbyMode.join => node.orchestrator.startJoining(),
    };
  }

  Future<void> _stop() async {
    _stateSub?.cancel();
    final node = _node;
    final bots = _bots.toList();
    setState(() {
      _node = null;
      _bots.clear();
    });
    for (final bot in bots) {
      await bot.orchestrator.stop();
      await bot.dispose();
    }
    if (node != null) {
      await node.orchestrator.stop();
      await node.dispose();
    }
  }

  /// Loopback only: spawn an extra in-process node that shares the primary
  /// node's LogBus (prefixed), so the whole election is visible on one
  /// screen. Host-mode bots populate the Join list with extra lobbies.
  Future<void> _addBot(LobbyMode mode) async {
    final node = _node;
    if (node == null) return;
    final bot = PlaygroundNode(
      displayName: 'bot${_bots.length + 1}',
      choice: _choice,
      log: node.log,
    );
    _bots.add(bot);
    setState(() {});
    await (mode == LobbyMode.host
        ? bot.orchestrator.startHosting()
        : bot.orchestrator.start());
  }

  /// Hosting shows members against the lobby's real capacity — which the
  /// transport can cap below what was asked for (Multipeer holds 8 peers
  /// including the host).
  String _stateLabel(LobbyState state, PlaygroundNode? node) {
    if (state is LobbyFailed) return '${state.label}: ${state.reason}';
    if (state is LobbySelecting) {
      return '${state.label} · ${state.lobbies.length} hosts';
    }
    if (state is LobbyHostingState && node != null) {
      return '${state.label} · ${state.roster.length}/'
          '${node.orchestrator.capacity} members';
    }
    if (state.roster.isEmpty) return state.label;
    return '${state.label} · ${state.roster.length} members';
  }

  Color _stateColor(LobbyState state) => switch (state) {
        LobbyHostingState() => Colors.amber.shade700,
        LobbyClientState() => Colors.green.shade700,
        LobbySelecting() => Colors.teal.shade700,
        LobbyFailed() => Colors.red.shade700,
        LobbyIdle() => Colors.grey.shade700,
        _ => Colors.blueGrey.shade700,
      };

  Future<void> _export(String kind) async {
    final node = _node;
    if (node == null) return;
    switch (kind) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: node.log.exportText()));
        _toast('Log copied to clipboard');
      case 'share-text':
        await SharePlus.instance
            .share(ShareParams(text: node.log.exportText()));
      case 'share-trace':
        await SharePlus.instance.share(ShareParams(
          text: node.log.exportJson(extra: {
            'instanceId': node.identity.instanceId,
            'displayName': node.identity.displayName,
            'backend': node.backend.name,
          }),
        ));
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 1)));
  }

  @override
  Widget build(BuildContext context) {
    final node = _node;
    final state = node?.orchestrator.state ?? const LobbyIdle();

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('MatchMatching Playground'),
          actions: [
            if (node != null)
              PopupMenuButton<String>(
                icon: const Icon(Icons.ios_share),
                onSelected: _export,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'copy', child: Text('Copy log')),
                  PopupMenuItem(
                      value: 'share-text', child: Text('Share log (text)')),
                  PopupMenuItem(
                      value: 'share-trace',
                      child: Text('Share trace (JSON)')),
                ],
              ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _nameController,
                      enabled: !_running,
                      decoration: const InputDecoration(
                        labelText: 'Display name',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: DropdownButtonFormField<BackendChoice>(
                      isExpanded: true,
                      initialValue: _choice,
                      decoration: const InputDecoration(
                        labelText: 'Backend',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final c in _choices)
                          DropdownMenuItem(value: c, child: Text(c.label)),
                      ],
                      onChanged: _running
                          ? null
                          : (c) => setState(() => _choice = c!),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_running)
                    FilledButton.icon(
                      onPressed: _stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('Stop'),
                    )
                  else ...[
                    FilledButton.icon(
                      onPressed: () => _start(LobbyMode.auto),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Auto'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _start(LobbyMode.host),
                      icon: const Icon(Icons.router),
                      label: const Text('Host'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _start(LobbyMode.join),
                      icon: const Icon(Icons.travel_explore),
                      label: const Text('Join'),
                    ),
                  ],
                  if (_running && _choice.id == 'loopback') ...[
                    OutlinedButton.icon(
                      onPressed: () => _addBot(LobbyMode.auto),
                      icon: const Icon(Icons.smart_toy),
                      label: Text('+ bot (${_bots.length})'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _addBot(LobbyMode.host),
                      icon: const Icon(Icons.router),
                      label: const Text('+ host bot'),
                    ),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: _stateColor(state),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _stateLabel(state, node),
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
            const TabBar(tabs: [
              Tab(text: 'Lobby'),
              Tab(text: 'Log'),
              Tab(text: 'Counters'),
            ]),
            Expanded(
              child: node == null
                  ? const Center(child: Text('Start a node to begin.'))
                  : TabBarView(
                      children: [
                        LobbyPanel(orchestrator: node.orchestrator),
                        LogPanel(log: node.log),
                        CountersPanel(counters: node.log.counters),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
