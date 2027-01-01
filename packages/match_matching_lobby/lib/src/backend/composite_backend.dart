import 'dart:async';
import 'dart:typed_data';

import '../core/identity.dart';
import '../core/log/log_bus.dart';
import '../core/log/log_entry.dart';
import '../protocol/beacon.dart';
import 'backend_event.dart';
import 'lobby_backend.dart';

/// Several transports behind one: a game searches the shared Wi-Fi and the
/// direct phone-to-phone radio at once, and a host is reachable over both.
///
/// [children] are in order of preference (put the LAN first). A lobby found on
/// several of them is reported once, under an id that stays the same while the
/// paths to it come and go; [connect] takes the best path and, when called
/// again after a failure, the next one.
///
/// A child that is refused its permissions, or fails to start, is left out and
/// listed in [unavailable]; the others carry on.
class CompositeBackend implements LobbyBackend {
  CompositeBackend({required this.children, required this.log})
      : assert(children.isNotEmpty) {
    for (final child in children) {
      _subs.add(child.events.listen((e) => _onChildEvent(child, e)));
    }
  }

  final List<LobbyBackend> children;
  final LogBus log;

  final _out = StreamController<BackendEvent>.broadcast();
  final List<StreamSubscription<BackendEvent>> _subs = [];

  /// Child name -> why it is not in use. Filled by [ensurePermissions] and
  /// [initialize]; lets the game say "turn on Bluetooth access" and go on.
  Map<String, String> get unavailable => Map.unmodifiable(_unavailable);
  final Map<String, String> _unavailable = {};

  /// Visible lobbies by hostInstanceId.
  final Map<String, _Lobby> _lobbies = {};

  /// Outbound: our id -> the link connect() last chose.
  final Map<String, _Link> _routes = {};

  /// Inbound: our id -> link.
  final Map<String, _Link> _inbound = {};

  Iterable<LobbyBackend> get _active =>
      children.where((c) => !_unavailable.containsKey(c.name));

  @override
  String get name => children.map((c) => c.name).join('+');

  /// The strictest of the active children.
  @override
  BackendCapabilities get capabilities {
    final caps = [for (final c in _active) c.capabilities];
    int? ceiling;
    for (final c in caps) {
      final max = c.maxSessionMembers;
      if (max != null && (ceiling == null || max < ceiling)) ceiling = max;
    }
    return BackendCapabilities(
      keepBrowsingUntilConnected:
          caps.any((c) => c.keepBrowsingUntilConnected),
      needsPermissions: caps.any((c) => c.needsPermissions),
      canDisconnectIndividualPeers:
          caps.every((c) => c.canDisconnectIndividualPeers),
      advertiseRefreshIsDisruptive:
          caps.any((c) => c.advertiseRefreshIsDisruptive),
      maxSessionMembers: ceiling,
    );
  }

  @override
  Stream<BackendEvent> get events => _out.stream;

  @override
  Future<bool> ensurePermissions() async {
    _unavailable.clear(); // the user may have been to Settings since
    for (final child in children) {
      try {
        if (!await child.ensurePermissions()) {
          _disable(child, 'permissions denied');
        }
      } catch (e) {
        _disable(child, '$e');
      }
    }
    return _active.isNotEmpty;
  }

  void _disable(LobbyBackend child, String why) {
    _unavailable[child.name] = why;
    log.warn(LogCategory.permission, '"${child.name}" left out: $why');
  }

  @override
  Future<void> initialize(Identity identity) async {
    _forgetAll();
    for (final child in _active.toList()) {
      try {
        await child.initialize(identity);
      } catch (e) {
        _disable(child, '$e');
        _out.add(BackendErrorEvent(
            operation: 'initialize', message: '${child.name}: $e'));
      }
    }
  }

  /// One transport failing must not take the others down with it.
  Future<void> _each(
      String operation, Future<void> Function(LobbyBackend) action) async {
    for (final child in _active.toList()) {
      try {
        await action(child);
      } catch (e) {
        _error(operation, '${child.name}: $e');
      }
    }
  }

  void _error(String operation, String message) {
    if (_out.isClosed) return;
    _out.add(BackendErrorEvent(operation: operation, message: message));
  }

  @override
  Future<void> startAdvertising(LobbyBeacon beacon) =>
      _each('advertise', (c) => c.startAdvertising(beacon));

  @override
  Future<void> stopAdvertising() =>
      _each('stopAdvertising', (c) => c.stopAdvertising());

  @override
  Future<void> startBrowsing() => _each('browse', (c) => c.startBrowsing());

  @override
  Future<void> stopBrowsing() =>
      _each('stopBrowsing', (c) => c.stopBrowsing());

  // ------------------------------------------------------------------- links

  @override
  Future<void> connect(String peerId) async {
    final lobby = _lobbies[_hostOf(peerId)];
    final paths = lobby?.sortedPaths(children) ?? const <_Path>[];
    if (lobby == null || paths.isEmpty) {
      _error('connect', '$peerId is no longer visible');
      return;
    }
    // Being asked again means the last path did not work out.
    final last = _routes[peerId];
    if (last != null && !last.connected) lobby.failed.add(last.child);
    if (paths.every((p) => lobby.failed.contains(p.child))) {
      lobby.failed.clear();
    }
    final path = paths.firstWhere((p) => !lobby.failed.contains(p.child));
    _routes[peerId] = _Link(path.child, path.peerId);
    log.native('connecting over "${path.child.name}"');
    try {
      await path.child.connect(path.peerId);
    } catch (e) {
      _error('connect', '${path.child.name}: $e');
    }
  }

  _Link? _linkOf(String peerId) => _routes[peerId] ?? _inbound[peerId];

  @override
  Future<void> disconnect(String peerId) async {
    final link = _linkOf(peerId);
    if (link != null) await link.child.disconnect(link.peerId);
  }

  @override
  Future<void> sendTo(String peerId, Uint8List bytes) async {
    final link = _linkOf(peerId);
    if (link != null) await link.child.sendTo(link.peerId, bytes);
  }

  @override
  Future<void> stopAll() async {
    // Every child, also one that was left out after a partial start.
    for (final child in children) {
      try {
        await child.stopAll();
      } catch (e) {
        log.native('"${child.name}" stopAll: $e');
      }
    }
    _forgetAll();
  }

  void _forgetAll() {
    _lobbies.clear();
    _routes.clear();
    _inbound.clear();
  }

  @override
  Future<void> dispose() async {
    for (final child in children) {
      try {
        await child.dispose();
      } catch (e) {
        log.native('"${child.name}" dispose: $e');
      }
    }
    for (final sub in _subs) {
      await sub.cancel();
    }
    await _out.close();
  }

  // ------------------------------------------------------------------ events

  static String _lobbyId(String hostInstanceId) => 'lobby:$hostInstanceId';
  static String _hostOf(String peerId) => peerId.startsWith('lobby:')
      ? peerId.substring('lobby:'.length)
      : peerId;

  /// Our id for a child's peer: the route to a lobby if we dialled it,
  /// otherwise somebody who came to us.
  String? _idOf(LobbyBackend child, String peerId) {
    for (final MapEntry(:key, :value) in _routes.entries) {
      if (value.child == child && value.peerId == peerId) return key;
    }
    final id = 'in:${child.name}:$peerId';
    return _inbound.containsKey(id) ? id : null;
  }

  void _onChildEvent(LobbyBackend child, BackendEvent event) {
    if (_out.isClosed) return;
    switch (event) {
      case PeerFound():
        _onFound(child, event);
      case PeerLost():
        _onLost(child, event);
      case PeerConnected(:final peerId, :final inbound):
        final id = inbound ? null : _idOf(child, peerId);
        if (id != null && _routes.containsKey(id)) {
          _routes[id]!.connected = true;
          _lobbies[_hostOf(id)]?.failed.clear();
          _out.add(PeerConnected(peerId: id));
        } else {
          final inId = 'in:${child.name}:$peerId';
          _inbound[inId] = _Link(child, peerId)..connected = true;
          _out.add(PeerConnected(peerId: inId, inbound: true));
        }
      case PeerDisconnected(:final peerId, :final reason):
        final id = _idOf(child, peerId);
        // Unknown: the echo of a path we have already given up on.
        if (id == null) return;
        _inbound.remove(id);
        // A link that worked and then dropped is no reason to avoid its path.
        if (_routes[id]?.connected ?? false) _routes.remove(id);
        _out.add(PeerDisconnected(peerId: id, reason: reason));
      case DataReceived(:final peerId, :final bytes):
        final id = _idOf(child, peerId);
        if (id != null) _out.add(DataReceived(peerId: id, bytes: bytes));
      case BackendErrorEvent(:final operation, :final message):
        // A late failure of an abandoned path must not abort the one in use.
        final current = operation != 'connect' ||
            _routes.values.any((l) => l.child == child && !l.connected);
        _error(current ? operation : 'connect (abandoned)',
            '${child.name}: $message');
    }
  }

  void _onFound(LobbyBackend child, PeerFound event) {
    final host = event.beacon.hostInstanceId;
    final lobby = _lobbies.putIfAbsent(host, _Lobby.new);
    final path = lobby.paths.putIfAbsent(child, () => _Path(child));
    path
      ..peerId = event.peerId
      ..sources.add(event.source);
    // The preferred path may be the one with the older member count; the
    // newest beacon is the truth.
    _out.add(PeerFound(
        peerId: _lobbyId(host), beacon: event.beacon, source: event.source));
  }

  void _onLost(LobbyBackend child, PeerLost event) {
    for (final MapEntry(key: host, value: lobby)
        in _lobbies.entries.toList()) {
      final path = lobby.paths[child];
      if (path == null || path.peerId != event.peerId) continue;
      path.sources.remove(event.source);
      if (path.sources.isEmpty) lobby.paths.remove(child);
      final elsewhere =
          lobby.paths.values.any((p) => p.sources.contains(event.source));
      if (!elsewhere) {
        _out.add(PeerLost(peerId: _lobbyId(host), source: event.source));
      }
      if (lobby.paths.isEmpty) _lobbies.remove(host);
    }
  }
}

/// One way to reach a lobby.
class _Path {
  _Path(this.child);

  final LobbyBackend child;
  String peerId = '';
  final Set<DiscoverySource> sources = {};
}

class _Lobby {
  final Map<LobbyBackend, _Path> paths = {};

  /// Paths that did not connect; cleared on success or when all have failed.
  final Set<LobbyBackend> failed = {};

  List<_Path> sortedPaths(List<LobbyBackend> order) => [
        for (final child in order)
          ?paths[child],
      ];
}

/// A transport link, up or being set up.
class _Link {
  _Link(this.child, this.peerId);

  final LobbyBackend child;
  final String peerId;
  bool connected = false;
}
