import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../core/log/log_bus.dart';
import '../../core/log/log_entry.dart';
import '../../protocol/constants.dart';
import '../../protocol/framing.dart';

/// One framed TCP link. peerId is always "ip:port" of the remote endpoint.
class TcpLink {
  TcpLink({
    required this.peerId,
    required this.socket,
    required this.log,
    required this.onMessage,
    required this.onClosed,
  }) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    socket.done.ignore(); // write errors also reach the listener below
    _sub = socket.listen(
      _onData,
      onError: (Object e) => _close('error: $e'),
      onDone: () => _close('remote closed'),
      cancelOnError: true,
    );
  }

  final String peerId;
  final Socket socket;
  final LogBus log;
  final void Function(String peerId, Uint8List bytes) onMessage;
  final void Function(String peerId, String reason) onClosed;

  final MessageFramer _framer = MessageFramer();
  late final StreamSubscription<Uint8List> _sub;
  bool _closed = false;

  void _onData(Uint8List chunk) {
    List<Uint8List> messages;
    try {
      messages = _framer.add(chunk);
    } on FramingException catch (e) {
      log.warn(LogCategory.connection, '$peerId stream corrupt: $e');
      _close('framing error');
      return;
    }
    for (final m in messages) {
      onMessage(peerId, m);
    }
  }

  void send(Uint8List payload) {
    if (_closed) return;
    try {
      socket.add(frameMessage(payload));
    } catch (e) {
      _close('send failed: $e');
    }
  }

  void _close(String reason) {
    if (_closed) return;
    _closed = true;
    _sub.cancel();
    socket.destroy();
    onClosed(peerId, reason);
  }

  /// Local disconnect. What was already sent (a reject, a bye) still goes
  /// out first: destroying the socket right away would throw it away.
  void destroy(String reason) {
    if (_closed) return;
    _closed = true;
    _sub.cancel();
    socket
        .flush()
        .timeout(const Duration(milliseconds: 500))
        .catchError((Object _) {})
        .whenComplete(socket.destroy);
    onClosed(peerId, reason);
  }
}

/// The host's listening side. Reports the actually bound port (the preferred
/// port may be taken — e.g. by another node on the same machine).
class TcpSessionServer {
  TcpSessionServer({required this.log});

  final LogBus log;
  ServerSocket? _server;

  int get port => _server?.port ?? 0;
  bool get isRunning => _server != null;

  Future<int> start({
    required void Function(TcpLink link) onInbound,
    required void Function(String peerId, Uint8List bytes) onMessage,
    required void Function(String peerId, String reason) onClosed,
  }) async {
    if (_server != null) return _server!.port;
    ServerSocket server;
    try {
      server = await ServerSocket.bind(
          InternetAddress.anyIPv4, ProtocolConstants.tcpSessionPort);
    } on SocketException {
      // Preferred port busy (typically a second node on this machine) —
      // fall back to ephemeral; the real port travels in the beacon.
      server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
    _server = server;
    log.connection('TCP session server listening on :${server.port}');
    server.listen((socket) {
      final peerId =
          '${socket.remoteAddress.address}:${socket.remotePort}';
      log.connection('inbound TCP from $peerId');
      onInbound(TcpLink(
        peerId: peerId,
        socket: socket,
        log: log,
        onMessage: onMessage,
        onClosed: onClosed,
      ));
    });
    return server.port;
  }

  Future<void> stop() async {
    await _server?.close();
    _server = null;
  }
}
