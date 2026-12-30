import 'dart:async';

import 'package:flutter/material.dart';

import 'package:match_matching_lobby/src/core/log/counters.dart';

/// Live dashboard of retry/failure/traffic counters and per-peer RTT stats.
class CountersPanel extends StatefulWidget {
  const CountersPanel({super.key, required this.counters});

  final Counters counters;

  @override
  State<CountersPanel> createState() => _CountersPanelState();
}

class _CountersPanelState extends State<CountersPanel> {
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.counters.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final values = widget.counters.values.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final rtt = widget.counters.rttByPeer.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final mono = const TextStyle(fontFamily: 'monospace', fontSize: 12);

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (values.isEmpty && rtt.isEmpty)
          const Text('No activity yet — start a node.'),
        for (final e in values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(child: Text(e.key, style: mono)),
                Text('${e.value}',
                    style: mono.copyWith(fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        if (rtt.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(top: 16, bottom: 4),
            child: Text('RTT per peer',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          for (final e in rtt)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('${e.key}: ${e.value}', style: mono),
            ),
        ],
      ],
    );
  }
}
