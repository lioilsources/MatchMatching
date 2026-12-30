import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:clock/clock.dart';

import 'counters.dart';
import 'log_entry.dart';

/// The observability spine: every layer (native pipe, backend, orchestrator,
/// session, UI) logs here; the on-screen panel and the exporter read from here.
///
/// Instantiable (each headless node owns one); the app UI uses a per-node
/// instance too and merely defaults to one for its primary node.
class LogBus {
  LogBus({this.capacity = 5000, this.nodeLabel = ''}) : _started = clock.now();

  final int capacity;

  /// Prefix shown when several in-process nodes share one screen (loopback).
  final String nodeLabel;

  final DateTime _started;
  final ListQueue<LogEntry> _entries = ListQueue();
  final _stream = StreamController<LogEntry>.broadcast();
  final Counters counters = Counters();
  int _seq = 0;

  Stream<LogEntry> get stream => _stream.stream;
  List<LogEntry> get entries => List.unmodifiable(_entries);

  LogEntry log(
    LogCategory category,
    String text, {
    LogSeverity severity = LogSeverity.info,
  }) {
    final now = clock.now();
    final entry = LogEntry(
      seq: _seq++,
      wallTime: now,
      sinceStart: now.difference(_started),
      category: category,
      severity: severity,
      text: nodeLabel.isEmpty ? text : '($nodeLabel) $text',
    );
    _entries.addLast(entry);
    while (_entries.length > capacity) {
      _entries.removeFirst();
    }
    _stream.add(entry);
    return entry;
  }

  void native(String text) => log(LogCategory.native, text);
  void discovery(String text) => log(LogCategory.discovery, text);
  void connection(String text) => log(LogCategory.connection, text);
  void session(String text) => log(LogCategory.session, text);
  void message(String text) => log(LogCategory.message, text);
  void permission(String text) => log(LogCategory.permission, text);
  void warn(LogCategory category, String text) =>
      log(category, text, severity: LogSeverity.warn);
  void error(String text) =>
      log(LogCategory.error, text, severity: LogSeverity.error);

  /// Human-readable export (clipboard/share).
  String exportText() => _entries.map((e) => e.format()).join('\n');

  /// Machine-readable export. Doubles as a device *trace*: the simulated
  /// backend can replay these entries as a regression test, so weird event
  /// orderings seen on hardware become permanent test fixtures.
  String exportJson({Map<String, dynamic> extra = const {}}) =>
      const JsonEncoder.withIndent('  ').convert({
        'app': 'MatchMatching',
        'exportedAt': clock.now().toIso8601String(),
        'startedAt': _started.toIso8601String(),
        'nodeLabel': nodeLabel,
        ...extra,
        ...counters.toJson(),
        'entries': _entries.map((e) => e.toJson()).toList(),
      });

  void dispose() {
    _stream.close();
    counters.dispose();
  }
}
