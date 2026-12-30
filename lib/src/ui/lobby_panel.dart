import 'dart:async';

import 'package:flutter/material.dart';

import 'package:match_matching_lobby/src/orchestrator/lobby_orchestrator.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';

/// Roster (with per-peer RTT) + chat while in a lobby; the joinable host
/// list while SELECTING (manual join mode).
class LobbyPanel extends StatefulWidget {
  const LobbyPanel({super.key, required this.orchestrator});

  final LobbyOrchestrator orchestrator;

  @override
  State<LobbyPanel> createState() => _LobbyPanelState();
}

class _LobbyPanelState extends State<LobbyPanel> {
  final _chatController = TextEditingController();
  final List<StreamSubscription<void>> _subs = [];

  @override
  void initState() {
    super.initState();
    _subs.add(widget.orchestrator.states.listen((_) => _refresh()));
    _subs.add(widget.orchestrator.chat.changes.listen((_) => _refresh()));
    _subs.add(
        widget.orchestrator.counters.changes.listen((_) => _refresh()));
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _chatController.dispose();
    super.dispose();
  }

  void _send() {
    final text = _chatController.text.trim();
    if (text.isEmpty) return;
    widget.orchestrator.sendChat(text);
    _chatController.clear();
  }

  Widget _hostList(BuildContext context, LobbySelecting state) {
    if (state.lobbies.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Searching for hosts…'),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        for (final lobby in state.lobbies)
          Card(
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.router),
              title: Text(lobby.beacon.hostName),
              subtitle: Text(
                '${lobby.hostInstanceId.substring(0, 8)}'
                '  ·  ${lobby.beacon.members}/${lobby.beacon.maxMembers}'
                '  ·  via ${lobby.sources.map((s) => s.label).join('+')}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
              trailing: FilledButton(
                onPressed: lobby.beacon.isFull
                    ? null
                    : () =>
                        widget.orchestrator.joinLobby(lobby.hostInstanceId),
                child: Text(lobby.beacon.isFull ? 'Full' : 'Join'),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final orchestrator = widget.orchestrator;
    final state = orchestrator.state;
    final roster = state.roster;
    final rtt = orchestrator.counters.rttByPeer;
    final chat = orchestrator.chat.entries;

    if (state is LobbySelecting) {
      return _hostList(context, state);
    }

    if (!orchestrator.inLobby) {
      return Center(
        child: Text('Not in a lobby (${state.label})',
            style: Theme.of(context).textTheme.bodyLarge),
      );
    }

    return Column(
      children: [
        SizedBox(
          height: 34.0 * roster.length + 8,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            children: [
              for (final entry in roster)
                Row(
                  children: [
                    Icon(
                      entry.isHost ? Icons.router : Icons.person,
                      size: 16,
                      color: entry.isHost ? Colors.amber : null,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${entry.displayName}'
                        '${entry.instanceId == orchestrator.identity.instanceId ? ' (me)' : ''}'
                        '  ·  ${entry.instanceId.substring(0, 8)}',
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (rtt[entry.displayName] != null)
                      Text('${rtt[entry.displayName]!.last.inMilliseconds} ms',
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 12)),
                  ],
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.all(8),
            itemCount: chat.length,
            itemBuilder: (context, i) {
              final entry = chat[chat.length - 1 - i];
              return Align(
                alignment: entry.isLocal
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 2),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: entry.isLocal
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${entry.fromName} #${entry.seq}',
                          style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                      Text(entry.text),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatController,
                    decoration: const InputDecoration(
                      hintText: 'Message the lobby…',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                    onPressed: _send, icon: const Icon(Icons.send)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
