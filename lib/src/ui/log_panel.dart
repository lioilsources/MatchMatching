import 'dart:async';

import 'package:flutter/material.dart';

import 'package:match_matching_lobby/src/core/log/log_bus.dart';
import 'package:match_matching_lobby/src/core/log/log_entry.dart';

/// Filterable, following log view — the playground's main debugging surface.
class LogPanel extends StatefulWidget {
  const LogPanel({super.key, required this.log});

  final LogBus log;

  @override
  State<LogPanel> createState() => _LogPanelState();
}

class _LogPanelState extends State<LogPanel> {
  final Set<LogCategory> _hidden = {};
  bool _follow = true;
  bool _warningsOnly = false;
  final _scroll = ScrollController();
  StreamSubscription<LogEntry>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.log.stream.listen((_) {
      if (!mounted) return;
      setState(() {});
      if (_follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Color _color(BuildContext context, LogEntry e) {
    final scheme = Theme.of(context).colorScheme;
    if (e.severity == LogSeverity.error) return scheme.error;
    if (e.severity == LogSeverity.warn) return Colors.orange;
    return switch (e.category) {
      LogCategory.discovery => Colors.lightBlue,
      LogCategory.connection => Colors.tealAccent,
      LogCategory.session => Colors.greenAccent,
      LogCategory.message => scheme.onSurfaceVariant,
      LogCategory.native => Colors.purpleAccent,
      LogCategory.permission => Colors.amber,
      LogCategory.error => scheme.error,
    };
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.log.entries
        .where((e) => !_hidden.contains(e.category))
        .where((e) =>
            !_warningsOnly || e.severity.index >= LogSeverity.warn.index)
        .toList();

    return Column(
      children: [
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              for (final category in LogCategory.values)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilterChip(
                    label: Text(category.name,
                        style: const TextStyle(fontSize: 11)),
                    selected: !_hidden.contains(category),
                    visualDensity: VisualDensity.compact,
                    onSelected: (on) => setState(() =>
                        on ? _hidden.remove(category) : _hidden.add(category)),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: FilterChip(
                  label:
                      const Text('⚠ only', style: TextStyle(fontSize: 11)),
                  selected: _warningsOnly,
                  visualDensity: VisualDensity.compact,
                  onSelected: (on) => setState(() => _warningsOnly = on),
                ),
              ),
              FilterChip(
                label: const Text('follow', style: TextStyle(fontSize: 11)),
                selected: _follow,
                visualDensity: VisualDensity.compact,
                onSelected: (on) => setState(() => _follow = on),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            itemCount: entries.length,
            itemBuilder: (context, i) {
              final e = entries[i];
              return SelectableText(
                e.format(),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  height: 1.35,
                  color: _color(context, e),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
