import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import '../backend/backend_event.dart';
import '../backend/lobby_backend.dart';
import '../core/identity.dart';
import '../core/log/counters.dart';
import '../core/log/log_bus.dart';
import '../core/log/log_entry.dart';
import '../protocol/beacon.dart';
import '../protocol/constants.dart';
import '../protocol/messages.dart';
import '../session/lobby_session.dart';
import 'lobby_state.dart';
import 'peer.dart';

/// How this node entered the mesh. Chosen per start; the wire protocol is
/// identical in every mode — only the local policy differs.
enum LobbyMode {
  /// One lobby per network: browse first, join what you find, host only
  /// when you find nothing. Split-brain resolves by smallest instanceId.
  auto,

  /// Explicit host: advertise immediately, never browse, never yield to a
  /// rival — several manual hosts on one network is a valid steady state.
  host,

  /// Explicit join: browse with no deadline and surface every visible host
  /// (SELECTING); the user picks one via [LobbyOrchestrator.joinLobby].
  join,
}

/// One application payload; see [LobbyOrchestrator.sendAppData].
class AppData {
  const AppData({required this.fromInstanceId, required this.payload});

  final String fromInstanceId;
  final Map<String, dynamic> payload;
}

/// One binary payload; see [LobbyOrchestrator.sendAppBytes].
class AppBytes {
  const AppBytes({required this.fromInstanceId, required this.bytes});

  final String fromInstanceId;
  final Uint8List bytes;
}

/// The transport-agnostic lobby state machine — the single place where
/// backend events acquire meaning. See docs/PROTOCOL.md for the transition
/// table this implements.
///
/// Design rules:
/// - Every transition emits a LogBus entry; every retry/failure bumps a
///   counter. The on-screen log IS the debugging story.
/// - All timers carry an epoch token; anything fired after a state change
///   that invalidated it is ignored (doodlebugs' token pattern — late
///   callbacks are the classic source of P2P heisenbugs).
/// - The orchestrator never throws on weird event orderings; it logs them.
class LobbyOrchestrator {
  LobbyOrchestrator({
    required this.backend,
    required this.identity,
    required this.log,
    this.timings = const LobbyTimings(),
    this.maxMembers = ProtocolConstants.maxMembersDefault,
    this.lobbyKey = '',
    this.appVersion = 0,
  });

  final LobbyBackend backend;
  final Identity identity;
  final LogBus log;
  final LobbyTimings timings;
  final int maxMembers;

  /// Only lobbies with the same key are visible; see [LobbyBeacon.lobbyKey].
  final String lobbyKey;

  /// Only members with the same version are let in; see
  /// [LobbyBeacon.appVersion].
  final int appVersion;

  final _appData = StreamController<AppData>.broadcast();
  final _appBytes = StreamController<AppBytes>.broadcast();

  /// Host side: when set, only these instance ids may (re)join.
  Set<String>? _lockedTo;

  String? _lastReject;

  final LobbyChat chat = LobbyChat();
  final PingTracker _pings = PingTracker();

  /// [maxMembers] clamped to what the transport can actually hold
  /// (Multipeer: 8 including the host). Resolved on first use so tests and
  /// the UI can read it before starting.
  int get capacity {
    final ceiling = backend.capabilities.maxSessionMembers;
    if (ceiling == null || maxMembers <= ceiling) return maxMembers;
    return ceiling;
  }

  LobbyState _state = const LobbyIdle();
  final _states = StreamController<LobbyState>.broadcast();

  LobbyMode _mode = LobbyMode.auto;

  /// Bumped whenever pending timers/futures become meaningless.
  int _epoch = 0;

  StreamSubscription<BackendEvent>? _backendSub;

  /// Lobbies currently visible, keyed by hostInstanceId.
  final Map<String, DiscoveredLobby> _visible = {};

  // --- connecting/handshaking ---
  DiscoveredLobby? _target;
  int _attempt = 0;
  Timer? _windowTimer;
  Timer? _graceTimer;
  Timer? _watchdog;
  Timer? _handshakeTimer;
  Timer? _rediscoveryTimer;

  // --- in lobby ---
  Timer? _pingTimer;
  String? _hostPeerId;
  String? _lobbyId;
  List<RosterEntry> _clientRoster = const [];

  /// Host side: connected members by peerId (never includes self).
  final Map<String, LobbyMember> _members = {};

  /// Host side: inbound connections we still expect a hello from.
  final Map<String, Timer> _pendingHellos = {};

  /// Host side: whether the backend is currently advertising us, and the
  /// timer coalescing member-count refreshes (see
  /// [BackendCapabilities.advertiseRefreshIsDisruptive]).
  bool _advertising = false;
  Timer? _advertiseRefreshTimer;

  /// Peers we disconnected on purpose: the backend's subsequent
  /// PeerDisconnected echo must not trigger retry/host-loss reactions —
  /// those were already handled where the disconnect was issued.
  final Set<String> _intentionalDisconnects = {};

  DateTime _hostLastHeard = DateTime.fromMillisecondsSinceEpoch(0);

  Counters get counters => log.counters;
  LobbyState get state => _state;
  Stream<LobbyState> get states => _states.stream;
  LobbyMode get mode => _mode;

  /// Payloads the app on the other side passed to [sendAppData].
  Stream<AppData> get appData => _appData.stream;

  /// Payloads the app on the other side passed to [sendAppBytes].
  Stream<AppBytes> get appBytes => _appBytes.stream;

  /// Why the last join attempt was refused; null once a new one starts.
  String? get lastReject => _lastReject;

  static const rejectProtocol = 'protocol version mismatch';
  static const rejectAppVersion = 'app version mismatch';
  static const rejectFull = 'lobby full';
  static const rejectLocked = 'game in progress';

  /// Host: from now on only the current members may come back. The lobby
  /// stays advertised so that they can find it.
  void lock() {
    if (!isHosting) return;
    _lockedTo = {for (final m in _members.values) m.entry.instanceId};
    _refreshAdvertising(immediate: true);
  }

  /// Host: strangers may join again.
  void unlock() {
    if (_lockedTo == null) return;
    _lockedTo = null;
    if (isHosting) _refreshAdvertising(immediate: true);
  }

  /// Host: to the member [toInstanceId]. Client: to the host, [toInstanceId]
  /// is ignored. Returns false when nobody is there to receive it.
  bool sendAppData(Map<String, dynamic> payload, {String? toInstanceId}) {
    final peerId = _appPeer(toInstanceId);
    if (peerId == null) return false;
    _sendTo(peerId, AppDataMessage(payload: payload));
    return true;
  }

  /// Like [sendAppData], for games with their own binary messages. Reliable
  /// and in order, like everything else here. Keep one message under 32 KB,
  /// the smallest limit among the transports.
  bool sendAppBytes(Uint8List bytes, {String? toInstanceId}) {
    final peerId = _appPeer(toInstanceId);
    if (peerId == null) return false;
    counters.inc(CounterNames.msgsOut);
    backend.sendTo(
        peerId,
        Uint8List(bytes.length + 1)
          ..[0] = ProtocolConstants.binaryMarker
          ..setRange(1, bytes.length + 1, bytes));
    return true;
  }

  String? _appPeer(String? toInstanceId) {
    if (!isHosting) return _state is LobbyClientState ? _hostPeerId : null;
    for (final m in _members.values) {
      if (m.entry.instanceId == toInstanceId) return m.peerId;
    }
    return null;
  }

  /// Who sent app data over this link: the owner of the link, never what the
  /// payload claims. Null for a non-member.
  String? _appSender(String peerId) {
    final from = isHosting
        ? _members[peerId]?.entry.instanceId
        : _state is LobbyClientState && peerId == _hostPeerId
            ? _lobbyId
            : null;
    if (from == null) {
      log.warn(LogCategory.message, 'app data from non-member $peerId ignored');
    }
    return from;
  }

  void _onAppData(String peerId, AppDataMessage msg) {
    final from = _appSender(peerId);
    if (from == null) return;
    _appData.add(AppData(fromInstanceId: from, payload: msg.payload));
  }

  /// Every lobby currently visible, in the SELECTING list order.
  List<DiscoveredLobby> get visibleLobbies => _sortedVisible();

  List<RosterEntry> get roster => _state.roster;

  bool get isHosting => _state is LobbyHostingState;
  bool get inLobby => _state is LobbyHostingState || _state is LobbyClientState;

  // ---------------------------------------------------------------- lifecycle

  /// Auto mode: browse first, join what you find, host when you find nothing.
  Future<void> start() => _start(LobbyMode.auto);

  /// Manual mode: host immediately; other manual hosts may coexist.
  Future<void> startHosting() => _start(LobbyMode.host);

  /// Manual mode: browse indefinitely and surface every visible host
  /// (SELECTING); the user picks one via [joinLobby].
  Future<void> startJoining() => _start(LobbyMode.join);

  Future<void> _start(LobbyMode mode) async {
    if (_state is! LobbyIdle && _state is! LobbyFailed) {
      log.warn(LogCategory.session, 'start() ignored in ${_state.label}');
      return;
    }
    _mode = mode;
    final epoch = ++_epoch;
    _setState(const LobbyRequestingPermissions());
    log.session('starting in ${mode.name} mode');
    log.permission('requesting permissions for backend "${backend.name}"');
    final granted = await backend.ensurePermissions();
    if (epoch != _epoch) {
      log.permission('permission result ($granted) arrived after stop() — ignored');
      return;
    }
    if (!granted) {
      counters.inc(CounterNames.backendErrors);
      log.error('permissions denied for backend "${backend.name}"');
      _setState(const LobbyFailed(reason: 'permissions denied'));
      return;
    }
    log.permission('permissions granted');
    if (capacity != maxMembers) {
      log.warn(
          LogCategory.session,
          'lobby capped at $capacity members by backend "${backend.name}" '
          '(asked for $maxMembers)');
    }
    await backend.initialize(identity);
    if (epoch != _epoch) return;
    _backendSub ??= backend.events.listen(_onBackendEvent);
    switch (mode) {
      case LobbyMode.auto:
        _startBrowsing(epoch);
      case LobbyMode.host:
        _becomeHost(epoch);
      case LobbyMode.join:
        _startSelecting(epoch);
    }
  }

  Future<void> stop() async {
    if (_state is LobbyIdle) return;
    log.session('stop() — leaving ${_state.label}');
    final bye = ByeMessage(instanceId: identity.instanceId).encode();
    if (_state is LobbyClientState && _hostPeerId != null) {
      await backend.sendTo(_hostPeerId!, bye);
      counters.inc(CounterNames.msgsOut);
    } else if (_state is LobbyHostingState) {
      for (final member in _members.values) {
        await backend.sendTo(member.peerId, bye);
        counters.inc(CounterNames.msgsOut);
      }
    }
    _epoch++;
    _cancelAllTimers();
    _resetLobbyBookkeeping();
    _visible.clear();
    await backend.stopAll();
    _setState(const LobbyIdle());
  }

  Future<void> dispose() async {
    _epoch++;
    _cancelAllTimers();
    await _backendSub?.cancel();
    await backend.dispose();
    await _appData.close();
    await _appBytes.close();
    chat.dispose();
    await _states.close();
  }

  // ---------------------------------------------------------------- browsing

  void _startBrowsing(int epoch, {bool clearVisible = true}) {
    if (clearVisible) _visible.clear();
    _resetLobbyBookkeeping();
    final jitter = Duration(
        milliseconds: identity.jitterMs(timings.browseJitterMax.inMilliseconds));
    final window = timings.browseWindow + jitter;
    _setState(LobbyBrowsing(windowEnds: clock.now().add(window)));
    log.discovery('browsing for ${window.inMilliseconds} ms '
        '(window ${timings.browseWindow.inMilliseconds} '
        '+ jitter ${jitter.inMilliseconds})');
    backend.startBrowsing();
    _windowTimer?.cancel();
    _windowTimer = Timer(window, () {
      if (epoch != _epoch || _state is! LobbyBrowsing) return;
      if (_joinableVisible().isNotEmpty) {
        // A beacon arrived inside the grace period straddling the window end.
        _connectToBestVisible();
        return;
      }
      log.discovery('browse window elapsed with no joinable lobby visible');
      _becomeHost(epoch);
    });
  }

  /// Manual-join mode: browse with no window timer and no auto-connect;
  /// every beacon change re-emits SELECTING with the current host list.
  void _startSelecting(int epoch, {bool clearVisible = true}) {
    if (epoch != _epoch) return;
    if (clearVisible) _visible.clear();
    _resetLobbyBookkeeping();
    _setState(LobbySelecting(lobbies: _sortedVisible()));
    log.discovery('selecting: browsing for hosts — waiting for the user to pick');
    backend.startBrowsing();
  }

  /// After a failure, resume discovery in whatever shape the mode dictates:
  /// auto goes back to the browse/host election, manual join back to the list.
  void _restartBrowsing({Duration delay = Duration.zero}) {
    final epoch = ++_epoch;
    _cancelAllTimers();
    _resetLobbyBookkeeping();
    void resume() {
      if (_mode == LobbyMode.join) {
        _startSelecting(epoch);
      } else {
        _startBrowsing(epoch);
      }
    }

    if (delay == Duration.zero) {
      resume();
      return;
    }
    _setState(LobbyRediscovering(resumesAt: clock.now().add(delay)));
    log.discovery(
        're-browsing in ${delay.inMilliseconds} ms (letting network settle)');
    _rediscoveryTimer = Timer(delay, () {
      if (epoch != _epoch) return;
      resume();
    });
  }

  void _onPeerFound(PeerFound event) {
    final beacon = event.beacon;
    if (beacon.hostInstanceId == identity.instanceId) return; // own echo
    if (beacon.lobbyKey != lobbyKey) return; // another app or group
    if (beacon.protocolVersion != ProtocolConstants.protocolVersion) {
      log.warn(
          LogCategory.discovery,
          'ignoring $beacon: protocol v${beacon.protocolVersion} '
          '(mine v${ProtocolConstants.protocolVersion})');
      return;
    }

    final known = _visible[beacon.hostInstanceId];
    if (known == null) {
      _visible[beacon.hostInstanceId] = DiscoveredLobby(
        peerId: event.peerId,
        beacon: beacon,
        firstSource: event.source,
        lastSeen: clock.now(),
      );
      counters.inc('peersFound.${event.source.label}');
      log.discovery('found $beacon via ${event.source.label}');
    } else {
      if (known.sources.add(event.source)) {
        counters.inc('peersFound.${event.source.label}');
        log.discovery(
            'lobby ${beacon.hostInstanceId.substring(0, 8)} also visible '
            'via ${event.source.label}');
      }
      known.beacon = beacon;
      known.peerId = event.peerId;
      known.lastSeen = clock.now();
    }

    switch (_state) {
      case LobbyBrowsing():
        // Grace period: let concurrent beacons arrive so every latecomer
        // converges on the same (lexicographically smallest) host.
        if (_graceTimer == null) {
          final epoch = _epoch;
          log.discovery('lobby visible — deciding in '
              '${timings.discoveryGrace.inMilliseconds} ms');
          _graceTimer = Timer(timings.discoveryGrace, () {
            _graceTimer = null;
            if (epoch != _epoch || _state is! LobbyBrowsing) return;
            _connectToBestVisible();
          });
        }
      case LobbyHostingState():
        _checkSplitBrain(_visible[beacon.hostInstanceId]!);
      case LobbySelecting():
        _setState(LobbySelecting(lobbies: _sortedVisible()));
      default:
        // CONNECTING/HANDSHAKING/IN_LOBBY: recorded in _visible, nothing more.
        break;
    }
  }

  void _onPeerLost(PeerLost event) {
    final lobby = _visible.values
        .where((l) => l.peerId == event.peerId)
        .toList();
    for (final l in lobby) {
      l.sources.remove(event.source);
      if (l.sources.isEmpty) {
        _visible.remove(l.hostInstanceId);
        log.discovery('lost sight of $l');
      }
    }
    if (lobby.isNotEmpty && _state is LobbySelecting) {
      _setState(LobbySelecting(lobbies: _sortedVisible()));
    }
  }

  List<DiscoveredLobby> _joinableVisible() =>
      _visible.values
          .where((l) =>
              !l.beacon.isFull &&
              !l.beacon.locked &&
              l.beacon.appVersion == appVersion)
          .toList();

  List<DiscoveredLobby> _sortedVisible() => _visible.values.toList()
    ..sort((a, b) {
      final byName = a.beacon.hostName.compareTo(b.beacon.hostName);
      return byName != 0
          ? byName
          : a.hostInstanceId.compareTo(b.hostInstanceId);
    });

  /// Deterministic convergence: everyone joins the lexicographically
  /// smallest hostInstanceId among the lobbies they can see.
  void _connectToBestVisible() {
    final candidates = _joinableVisible()
      ..sort((a, b) => a.hostInstanceId.compareTo(b.hostInstanceId));
    if (candidates.isEmpty) return;
    _beginConnect(candidates.first);
  }

  /// Manual-join mode: the user picked a host from the SELECTING list.
  void joinLobby(String hostInstanceId) {
    if (_state is! LobbySelecting) {
      log.warn(LogCategory.session,
          'joinLobby() ignored in ${_state.label}');
      return;
    }
    final target = _visible[hostInstanceId];
    if (target == null) {
      log.warn(LogCategory.session,
          'joinLobby: lobby ${hostInstanceId.substring(0, 8)} is no longer '
          'visible');
      return;
    }
    // A locked lobby may still count our own dead link: let the host decide.
    if (target.beacon.isFull && !target.beacon.locked) {
      log.warn(LogCategory.session, 'joinLobby: $target is full');
      return;
    }
    log.session('user picked $target');
    _lastReject = null;
    _beginConnect(target);
  }

  // -------------------------------------------------------------- connecting

  void _beginConnect(DiscoveredLobby target, {int attempt = 1}) {
    final epoch = ++_epoch;
    _windowTimer?.cancel();
    _graceTimer?.cancel();
    _graceTimer = null;
    _target = target;
    _attempt = attempt;
    _setState(LobbyConnecting(target: target, attempt: attempt));
    counters.inc(CounterNames.connectAttempts);
    log.connection('connecting to $target '
        '(attempt $attempt/${timings.connectMaxAttempts})');
    if (!backend.capabilities.keepBrowsingUntilConnected) {
      backend.stopBrowsing();
    } else if (attempt == 1) {
      log.connection(
          'keeping browser alive until connected (backend requires it)');
    }
    backend.connect(target.peerId);
    _watchdog?.cancel();
    _watchdog = Timer(timings.connectAttemptTimeout, () {
      if (epoch != _epoch || _state is! LobbyConnecting) return;
      log.warn(LogCategory.connection,
          'connect attempt $_attempt timed out after '
          '${timings.connectAttemptTimeout.inMilliseconds} ms');
      _dropPeer(target.peerId);
      _retryOrGiveUp(target);
    });
  }

  void _retryOrGiveUp(DiscoveredLobby target) {
    if (_attempt < timings.connectMaxAttempts) {
      counters.inc(CounterNames.connectRetries);
      _beginConnect(target, attempt: _attempt + 1);
    } else {
      counters.inc(CounterNames.connectFailures);
      log.error('giving up on $target after '
          '${timings.connectMaxAttempts} attempts — restarting discovery');
      _restartBrowsing();
    }
  }

  void _onConnectedToTarget(String peerId) {
    final epoch = ++_epoch;
    _watchdog?.cancel();
    _intentionalDisconnects.remove(peerId); // fresh link, old markers void
    if (backend.capabilities.keepBrowsingUntilConnected) {
      backend.stopBrowsing();
    }
    final target = _target!;
    _setState(LobbyHandshaking(target: target));
    log.connection('transport connected to $target — sending hello');
    _sendTo(
        peerId,
        HelloMessage(
            instanceId: identity.instanceId,
            displayName: identity.displayName,
            appVersion: appVersion));
    _handshakeTimer?.cancel();
    _handshakeTimer = Timer(timings.handshakeTimeout, () {
      if (epoch != _epoch || _state is! LobbyHandshaking) return;
      counters.inc(CounterNames.handshakeTimeouts);
      log.warn(LogCategory.connection,
          'handshake timed out after ${timings.handshakeTimeout.inMilliseconds} ms');
      _dropPeer(peerId);
      _restartBrowsing();
    });
  }

  // ----------------------------------------------------------------- hosting

  LobbyBeacon _myBeacon() => LobbyBeacon(
        hostInstanceId: identity.instanceId,
        hostName: identity.displayName,
        members: 1 + _members.length,
        maxMembers: capacity,
        lobbyKey: lobbyKey,
        appVersion: appVersion,
        locked: _lockedTo != null,
      );

  RosterEntry get _selfEntry => RosterEntry(
        instanceId: identity.instanceId,
        displayName: identity.displayName,
        isHost: isHosting,
      );

  List<RosterEntry> _hostRoster() =>
      [_selfEntry, for (final m in _members.values) m.entry];

  void _becomeHost(int epoch) {
    if (epoch != _epoch) return;
    if (_mode == LobbyMode.auto) counters.inc(CounterNames.hostElections);
    _setState(LobbyHostingState(roster: _hostRoster()));
    log.session('becoming HOST — advertising ${_myBeacon()}');
    _refreshAdvertising(immediate: true);
    if (_mode == LobbyMode.auto) {
      // Keep browsing: split-brain guard. If another host appears and my
      // lobby is still empty, the tie-break below resolves it. A manual host
      // never browses — rival hosts are a valid steady state there.
      backend.startBrowsing();
    }
    _startPingLoop();
  }

  /// Publish the current member count — and, on a transport that cannot cut
  /// one peer, go quiet once the lobby is full.
  ///
  /// A full lobby normally keeps advertising, so the host list can show it as
  /// Full (docs/PROTOCOL.md §4) and a late hello is simply rejected. On
  /// Multipeer that costs more than a rejection: the advertiser auto-accepts
  /// invitations, so the latecomer burns one of the transport's 8 session
  /// slots and then cannot be kicked out of it again. There, silence is the
  /// only way to hold a seat.
  void _refreshAdvertising({bool immediate = false}) {
    if (!isHosting) return;
    final beacon = _myBeacon();
    if (beacon.isFull && !backend.capabilities.canDisconnectIndividualPeers) {
      _stopAdvertising('lobby full (${beacon.members}/$capacity) and '
          '"${backend.name}" cannot evict a latecomer');
      return;
    }
    final disruptive = backend.capabilities.advertiseRefreshIsDisruptive;
    if (immediate || !disruptive || !_advertising) {
      _advertiseRefreshTimer?.cancel();
      _advertiseRefreshTimer = null;
      _advertise(beacon);
      return;
    }
    if (_advertiseRefreshTimer != null) return; // already coalescing
    final epoch = _epoch;
    _advertiseRefreshTimer = Timer(timings.advertiseRefreshDebounce, () {
      _advertiseRefreshTimer = null;
      if (epoch != _epoch || !isHosting) return;
      final current = _myBeacon();
      if (current.isFull &&
          !backend.capabilities.canDisconnectIndividualPeers) {
        _stopAdvertising('lobby full (${current.members}/$capacity)');
      } else {
        _advertise(current);
      }
    });
  }

  void _advertise(LobbyBeacon beacon) {
    _advertising = true;
    backend.startAdvertising(beacon);
  }

  void _stopAdvertising(String why) {
    _advertiseRefreshTimer?.cancel();
    _advertiseRefreshTimer = null;
    if (!_advertising) return;
    _advertising = false;
    log.session('no longer advertising: $why');
    backend.stopAdvertising();
  }

  void _checkSplitBrain(DiscoveredLobby rival) {
    if (rival.hostInstanceId == identity.instanceId) return;
    if (_mode != LobbyMode.auto) {
      log.discovery('rival host $rival visible — manual host never yields');
      return;
    }
    if (rival.beacon.isFull) return; // can't join it anyway
    if (_members.isNotEmpty) {
      log.warn(LogCategory.discovery,
          'rival host $rival seen, but my lobby has members — keep hosting');
      return;
    }
    if (identity.instanceId.compareTo(rival.hostInstanceId) > 0) {
      counters.inc(CounterNames.splitBrainYields);
      log.session('split-brain: yielding to $rival (their id sorts lower)');
      _stopAdvertising('yielding to $rival');
      _stopPingLoop();
      _beginConnect(rival);
    } else {
      log.discovery(
          'split-brain: rival host $rival seen — my id sorts lower, keep hosting');
    }
  }

  void _onInboundConnection(String peerId) {
    final epoch = _epoch;
    _intentionalDisconnects.remove(peerId); // fresh link, old markers void
    log.connection('inbound connection from $peerId — awaiting hello');
    _pendingHellos[peerId]?.cancel();
    _pendingHellos[peerId] = Timer(timings.handshakeTimeout, () {
      if (epoch != _epoch) return;
      _pendingHellos.remove(peerId);
      counters.inc(CounterNames.handshakeTimeouts);
      log.warn(LogCategory.connection,
          'no hello from $peerId within '
          '${timings.handshakeTimeout.inMilliseconds} ms — dropping');
      _dropPeer(peerId);
    });
  }

  void _onHello(String peerId, HelloMessage hello) {
    final pending = _pendingHellos.remove(peerId);
    if (!isHosting || pending == null) {
      // Not hosting, an unannounced peer, or a duplicate hello — all ignored.
      pending?.cancel();
      log.warn(LogCategory.session,
          'hello from $peerId while ${_state.label} — ignored');
      return;
    }
    pending.cancel();
    if (hello.protocolVersion != ProtocolConstants.protocolVersion) {
      counters.inc(CounterNames.handshakeRejects);
      log.warn(LogCategory.session,
          'rejecting ${hello.displayName}: protocol v${hello.protocolVersion}');
      _sendTo(peerId, const RejectMessage(reason: rejectProtocol));
      _dropPeer(peerId);
      return;
    }
    if (hello.appVersion != appVersion) {
      counters.inc(CounterNames.handshakeRejects);
      log.warn(LogCategory.session,
          'rejecting ${hello.displayName}: app v${hello.appVersion}');
      _sendTo(peerId, const RejectMessage(reason: rejectAppVersion));
      _dropPeer(peerId);
      return;
    }
    if (_lockedTo?.contains(hello.instanceId) == false) {
      counters.inc(CounterNames.handshakeRejects);
      log.warn(LogCategory.session,
          'rejecting ${hello.displayName}: game in progress');
      _sendTo(peerId, const RejectMessage(reason: rejectLocked));
      _dropPeer(peerId);
      return;
    }
    // Back on a new link before the old one timed out: the new link wins,
    // otherwise the member would sit in the roster twice.
    final stale = _members.values
        .where((m) => m.entry.instanceId == hello.instanceId)
        .firstOrNull;
    if (stale != null) {
      log.session('${hello.displayName} is back on a new link');
      _members.remove(stale.peerId);
      _pings.forget(stale.peerId);
      _dropPeer(stale.peerId);
    }
    if (1 + _members.length >= capacity) {
      counters.inc(CounterNames.handshakeRejects);
      log.warn(
          LogCategory.session, 'rejecting ${hello.displayName}: lobby full');
      _sendTo(peerId, const RejectMessage(reason: rejectFull));
      _dropPeer(peerId);
      return;
    }
    _members[peerId] = LobbyMember(
      peerId: peerId,
      entry: RosterEntry(
          instanceId: hello.instanceId,
          displayName: hello.displayName,
          isHost: false),
      lastHeard: clock.now(),
    );
    counters.inc(CounterNames.membersJoined);
    log.session('${hello.displayName} joined '
        '(${1 + _members.length}/$capacity members)');
    _sendTo(
        peerId,
        WelcomeMessage(lobbyId: identity.instanceId, roster: _hostRoster()));
    _broadcastRoster(except: peerId);
    _refreshAdvertising();
    _setState(LobbyHostingState(roster: _hostRoster()));
  }

  void _broadcastRoster({String? except}) {
    final msg = RosterMessage(roster: _hostRoster());
    for (final member in _members.values) {
      if (member.peerId == except) continue;
      _sendTo(member.peerId, msg);
    }
  }

  void _removeMember(String peerId, String why) {
    final member = _members.remove(peerId);
    if (member == null) return;
    counters.inc(CounterNames.membersLeft);
    _pings.forget(peerId);
    log.session('${member.entry.displayName} left ($why) — '
        '${1 + _members.length}/$capacity members');
    _broadcastRoster();
    _refreshAdvertising();
    _setState(LobbyHostingState(roster: _hostRoster()));
  }

  // ------------------------------------------------------------------ client

  void _onWelcome(String peerId, WelcomeMessage welcome) {
    final state = _state;
    if (state is! LobbyHandshaking || peerId != state.target.peerId) {
      log.warn(LogCategory.session,
          'welcome from $peerId while ${_state.label} — ignored');
      return;
    }
    _handshakeTimer?.cancel();
    if (welcome.protocolVersion != ProtocolConstants.protocolVersion) {
      counters.inc(CounterNames.handshakeRejects);
      log.warn(LogCategory.session,
          'host speaks protocol v${welcome.protocolVersion} — leaving');
      _dropPeer(peerId);
      _restartBrowsing();
      return;
    }
    _hostPeerId = peerId;
    _lobbyId = welcome.lobbyId;
    _clientRoster = welcome.roster;
    _hostLastHeard = clock.now();
    _setState(LobbyClientState(
        lobbyId: welcome.lobbyId, hostPeerId: peerId, roster: welcome.roster));
    log.session('joined lobby ${welcome.lobbyId.substring(0, 8)} — '
        'roster: ${welcome.roster.join(', ')}');
    _startPingLoop();
  }

  void _onHostGone(String why) {
    counters.inc(CounterNames.reconnects);
    log.warn(LogCategory.session, 'host gone ($why) — will rediscover');
    _restartBrowsing(delay: timings.hostLossRediscoveryDelay);
  }

  // ------------------------------------------------------------- ping loop

  void _startPingLoop() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(timings.pingInterval, (_) => _pingTick());
  }

  void _stopPingLoop() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _pings.clear();
  }

  void _pingTick() {
    final now = clock.now();
    if (_state is LobbyClientState && _hostPeerId != null) {
      if (now.difference(_hostLastHeard) > timings.peerTimeout) {
        counters.inc(CounterNames.peerTimeouts);
        _dropPeer(_hostPeerId!);
        _onHostGone('no traffic for ${timings.peerTimeout.inMilliseconds} ms');
        return;
      }
      final (nonce, t0Ms) = _pings.issue(_hostPeerId!);
      _sendTo(_hostPeerId!, PingMessage(nonce: nonce, t0Ms: t0Ms));
    } else if (isHosting) {
      for (final member in _members.values.toList()) {
        if (now.difference(member.lastHeard) > timings.peerTimeout) {
          counters.inc(CounterNames.peerTimeouts);
          _dropPeer(member.peerId);
          _removeMember(member.peerId,
              'no traffic for ${timings.peerTimeout.inMilliseconds} ms');
          continue;
        }
        final (nonce, t0Ms) = _pings.issue(member.peerId);
        _sendTo(member.peerId, PingMessage(nonce: nonce, t0Ms: t0Ms));
      }
    }
  }

  // -------------------------------------------------------------------- chat

  void sendChat(String text) {
    if (!inLobby) {
      log.warn(LogCategory.message, 'chat dropped — not in a lobby');
      return;
    }
    final msg = ChatMessage(
      fromInstanceId: identity.instanceId,
      fromName: identity.displayName,
      seq: chat.takeSeq(),
      text: text,
      sentAtMs: clock.now().millisecondsSinceEpoch,
    );
    chat.add(
        fromInstanceId: msg.fromInstanceId,
        fromName: msg.fromName,
        seq: msg.seq,
        text: text,
        isLocal: true);
    if (_state is LobbyClientState && _hostPeerId != null) {
      _sendTo(_hostPeerId!, msg);
    } else if (isHosting) {
      for (final member in _members.values) {
        _sendTo(member.peerId, msg);
      }
    }
  }

  void _onChat(String peerId, ChatMessage msg) {
    chat.add(
        fromInstanceId: msg.fromInstanceId,
        fromName: msg.fromName,
        seq: msg.seq,
        text: msg.text,
        isLocal: false);
    log.message('chat #${msg.seq} from ${msg.fromName}: "${msg.text}"');
    if (isHosting) {
      // Star topology: host relays to everyone except the sender.
      for (final member in _members.values) {
        if (member.peerId == peerId) continue;
        _sendTo(member.peerId, msg);
      }
    }
  }

  // -------------------------------------------------------------- dispatcher

  void _onBackendEvent(BackendEvent event) {
    switch (event) {
      case PeerFound():
        _onPeerFound(event);
      case PeerLost():
        _onPeerLost(event);
      case PeerConnected():
        _onPeerConnected(event);
      case PeerDisconnected():
        _onPeerDisconnected(event);
      case DataReceived():
        _onDataReceived(event);
      case BackendErrorEvent():
        counters.inc(CounterNames.backendErrors);
        log.error('backend ${event.operation}: ${event.message}');
        if (_state is LobbyConnecting &&
            _target != null &&
            event.operation == 'connect') {
          _watchdog?.cancel();
          _retryOrGiveUp(_target!);
        }
    }
  }

  void _onPeerConnected(PeerConnected event) {
    switch (_state) {
      case LobbyConnecting(:final target) when event.peerId == target.peerId:
        _onConnectedToTarget(event.peerId);
      case LobbyHostingState():
        _onInboundConnection(event.peerId);
      default:
        log.warn(LogCategory.connection,
            'unexpected connection from ${event.peerId} while ${_state.label} '
            '— dropping');
        _dropPeer(event.peerId);
    }
  }

  void _onPeerDisconnected(PeerDisconnected event) {
    final peerId = event.peerId;
    if (_intentionalDisconnects.remove(peerId)) {
      log.connection('disconnect echo from $peerId (locally initiated)');
      return;
    }
    switch (_state) {
      case LobbyConnecting(:final target) when peerId == target.peerId:
        _watchdog?.cancel();
        log.warn(LogCategory.connection,
            'target dropped mid-connect (${event.reason}) — retrying now');
        _retryOrGiveUp(target);
      case LobbyHandshaking(:final target) when peerId == target.peerId:
        _handshakeTimer?.cancel();
        counters.inc(CounterNames.handshakeTimeouts);
        log.warn(LogCategory.connection,
            'connection dropped during handshake (${event.reason})');
        _restartBrowsing();
      case LobbyClientState() when peerId == _hostPeerId:
        _onHostGone('disconnected: ${event.reason}');
      case LobbyHostingState():
        _pendingHellos.remove(peerId)?.cancel();
        _removeMember(peerId, 'disconnected: ${event.reason}');
      default:
        break;
    }
  }

  void _onDataReceived(DataReceived event) {
    counters.inc(CounterNames.msgsIn);
    if (event.bytes.isNotEmpty &&
        event.bytes[0] == ProtocolConstants.binaryMarker) {
      _touch(event.peerId);
      final from = _appSender(event.peerId);
      if (from == null) return;
      _appBytes.add(AppBytes(
          fromInstanceId: from, bytes: Uint8List.sublistView(event.bytes, 1)));
      return;
    }
    final msg = LobbyMessage.decode(event.bytes);
    if (msg == null) {
      counters.inc(CounterNames.decodeErrors);
      log.warn(LogCategory.message,
          'undecodable ${event.bytes.length}-byte message from ${event.peerId}');
      return;
    }
    _touch(event.peerId);
    switch (msg) {
      case HelloMessage():
        _onHello(event.peerId, msg);
      case WelcomeMessage():
        _onWelcome(event.peerId, msg);
      case RejectMessage():
        if (_state case LobbyHandshaking(:final target)
            when event.peerId == target.peerId) {
          _handshakeTimer?.cancel();
          counters.inc(CounterNames.handshakeRejects);
          _lastReject = msg.reason;
          log.warn(LogCategory.session, 'host rejected us: ${msg.reason}');
          _dropPeer(event.peerId);
          _restartBrowsing();
        }
      case RosterMessage():
        if (_state is LobbyClientState && event.peerId == _hostPeerId) {
          _clientRoster = msg.roster;
          log.session('roster update: ${msg.roster.join(', ')}');
          _setState(LobbyClientState(
              lobbyId: _lobbyId!,
              hostPeerId: _hostPeerId!,
              roster: msg.roster));
        }
      case ChatMessage():
        _onChat(event.peerId, msg);
      case PingMessage():
        _sendTo(event.peerId, PongMessage(nonce: msg.nonce, t0Ms: msg.t0Ms));
      case PongMessage():
        final rtt = _pings.acceptPong(event.peerId, msg.nonce);
        if (rtt == null) {
          log.warn(LogCategory.message,
              'stale/unknown pong (nonce ${msg.nonce}) from ${event.peerId}');
        } else {
          counters.recordRtt(_labelFor(event.peerId), rtt);
        }
      case AppDataMessage():
        _onAppData(event.peerId, msg);
      case ByeMessage():
        log.session('bye from ${event.peerId}');
        if (_state is LobbyClientState && event.peerId == _hostPeerId) {
          _onHostGone('host said bye');
        } else if (isHosting) {
          _dropPeer(event.peerId);
          _removeMember(event.peerId, 'said bye');
        }
    }
  }

  // ----------------------------------------------------------------- helpers

  void _touch(String peerId) {
    final now = clock.now();
    if (peerId == _hostPeerId) _hostLastHeard = now;
    _members[peerId]?.lastHeard = now;
  }

  String _labelFor(String peerId) {
    final member = _members[peerId];
    if (member != null) return member.entry.displayName;
    if (peerId == _hostPeerId) {
      for (final e in _clientRoster) {
        if (e.isHost) return e.displayName;
      }
      return 'host';
    }
    return peerId;
  }

  /// Disconnect a peer on our initiative; marks the peer so the backend's
  /// PeerDisconnected echo is not re-interpreted as a network failure.
  ///
  /// A host on a backend without per-peer disconnect (MCSession) cannot
  /// actually cut the link: it asks the peer to leave instead. Marking such a
  /// peer would be a trap — no echo is coming, so the marker would sit there
  /// and swallow the peer's *real* disconnect later, leaving a ghost member
  /// in a lobby with only 8 slots.
  void _dropPeer(String peerId) {
    final canCut = backend.capabilities.canDisconnectIndividualPeers ||
        !isHosting; // as a client the host is our only peer — a full
                    // session teardown is exactly what we want
    if (canCut) {
      _intentionalDisconnects.add(peerId);
    } else {
      log.warn(
          LogCategory.connection,
          'cannot cut $peerId on backend "${backend.name}" — sending bye and '
          'dropping it from the roster; the transport link lingers until the '
          'peer leaves');
      _sendTo(peerId, ByeMessage(instanceId: identity.instanceId));
    }
    backend.disconnect(peerId);
  }

  void _sendTo(String peerId, LobbyMessage msg) {
    counters.inc(CounterNames.msgsOut);
    backend.sendTo(peerId, msg.encode());
  }

  void _setState(LobbyState next) {
    final prev = _state;
    _state = next;
    if (prev.label != next.label) {
      log.session('state: ${prev.label} -> ${next.label}');
    }
    _states.add(next);
  }

  void _resetLobbyBookkeeping() {
    _lockedTo = null;
    _target = null;
    _attempt = 0;
    _hostPeerId = null;
    _lobbyId = null;
    _clientRoster = const [];
    for (final t in _pendingHellos.values) {
      t.cancel();
    }
    _pendingHellos.clear();
    _members.clear();
    _stopPingLoop();
  }

  void _cancelAllTimers() {
    _advertiseRefreshTimer?.cancel();
    _advertiseRefreshTimer = null;
    _advertising = false;
    _windowTimer?.cancel();
    _graceTimer?.cancel();
    _graceTimer = null;
    _watchdog?.cancel();
    _handshakeTimer?.cancel();
    _rediscoveryTimer?.cancel();
    _stopPingLoop();
  }
}
