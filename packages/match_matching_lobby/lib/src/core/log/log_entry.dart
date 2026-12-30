enum LogCategory {
  /// Raw native-plugin callbacks, logged before any interpretation.
  native,
  discovery,
  connection,
  session,
  message,
  permission,
  error,
}

enum LogSeverity { debug, info, warn, error }

class LogEntry {
  LogEntry({
    required this.seq,
    required this.wallTime,
    required this.sinceStart,
    required this.category,
    required this.severity,
    required this.text,
  });

  final int seq;
  final DateTime wallTime;

  /// Monotonic offset from LogBus creation — immune to wall-clock jumps,
  /// which matters when diffing exported logs from two devices.
  final Duration sinceStart;

  final LogCategory category;
  final LogSeverity severity;
  final String text;

  String get categoryLabel => category.name.toUpperCase();

  String format() {
    final t = sinceStart;
    final mins = t.inMinutes;
    final secs = (t.inMilliseconds % 60000) / 1000.0;
    final stamp = '+${mins.toString().padLeft(2, '0')}:'
        '${secs.toStringAsFixed(3).padLeft(6, '0')}';
    final sev = severity == LogSeverity.info ? '' : ' ${severity.name.toUpperCase()}';
    return '$stamp [$categoryLabel]$sev $text';
  }

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'wallTime': wallTime.toIso8601String(),
        'sinceStartMs': sinceStart.inMilliseconds,
        'category': category.name,
        'severity': severity.name,
        'text': text,
      };
}
