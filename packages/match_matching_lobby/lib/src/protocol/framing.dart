import 'dart:typed_data';

import 'constants.dart';

/// Wire framing for stream transports (TCP): [uint32 BE length][payload].
/// Message-based transports (UDP, Multipeer, Nearby) skip framing entirely —
/// they already deliver whole messages.
///
/// Ported from Kiran's tyrian_mobile protocol.dart, simplified: no separate
/// type byte — the message type lives inside the JSON payload.
Uint8List frameMessage(Uint8List payload) {
  final frame = Uint8List(4 + payload.length);
  ByteData.view(frame.buffer).setUint32(0, payload.length);
  frame.setRange(4, frame.length, payload);
  return frame;
}

class FramingException implements Exception {
  FramingException(this.message);
  final String message;

  @override
  String toString() => 'FramingException: $message';
}

/// Reassembles complete payloads from an arbitrary chunking of the stream.
class MessageFramer {
  MessageFramer({this.maxFrameBytes = ProtocolConstants.maxFrameBytes});

  final int maxFrameBytes;
  final BytesBuilder _buffer = BytesBuilder();

  /// Feed raw bytes from the socket; returns every payload completed by this
  /// chunk (usually 0 or 1, but a burst can contain several).
  ///
  /// Throws [FramingException] on an impossible length — the caller should
  /// treat the stream as corrupt and drop the connection.
  List<Uint8List> add(List<int> chunk) {
    _buffer.add(chunk);
    final messages = <Uint8List>[];
    var data = _buffer.toBytes();
    var offset = 0;

    while (data.length - offset >= 4) {
      final length = ByteData.view(data.buffer, data.offsetInBytes + offset, 4)
          .getUint32(0);
      if (length > maxFrameBytes) {
        _buffer.clear();
        throw FramingException(
            'frame length $length exceeds max $maxFrameBytes');
      }
      if (data.length - offset - 4 < length) break; // incomplete frame
      messages.add(
          Uint8List.sublistView(data, offset + 4, offset + 4 + length));
      offset += 4 + length;
    }

    if (offset > 0) {
      final rest = Uint8List.sublistView(data, offset);
      _buffer.clear();
      _buffer.add(rest);
      // Detach returned views from the builder's buffer.
      for (var i = 0; i < messages.length; i++) {
        messages[i] = Uint8List.fromList(messages[i]);
      }
    }
    return messages;
  }

  int get pendingBytes => _buffer.length;

  void reset() => _buffer.clear();
}
