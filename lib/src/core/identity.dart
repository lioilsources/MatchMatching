import 'dart:math';

/// Who this node is. A fresh [instanceId] is generated per app launch —
/// the id only has to be unique and stable for the lifetime of one session.
class Identity {
  Identity({required this.instanceId, required this.displayName});

  Identity.generate({required String displayName})
      : this(instanceId: newInstanceId(), displayName: displayName);

  final String instanceId;
  final String displayName;

  String get shortId => instanceId.substring(0, 8);

  /// UUID v4 without external packages.
  static String newInstanceId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10
    final hex =
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// Deterministic jitter in [0, maxMs) derived from the instanceId (FNV-1a),
  /// so a node's browse window is stable within a session but staggered
  /// across nodes — same trick doodlebugs used to avoid split-brain.
  int jitterMs(int maxMs) {
    if (maxMs <= 0) return 0;
    var hash = 0x811c9dc5;
    for (final unit in instanceId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash % maxMs;
  }
}
