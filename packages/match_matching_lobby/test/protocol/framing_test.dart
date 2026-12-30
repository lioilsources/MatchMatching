import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/protocol/framing.dart';

Uint8List bytes(List<int> list) => Uint8List.fromList(list);

void main() {
  group('frameMessage', () {
    test('prepends 4-byte big-endian length', () {
      final frame = frameMessage(bytes([1, 2, 3]));
      expect(frame, [0, 0, 0, 3, 1, 2, 3]);
    });

    test('zero-length payload', () {
      expect(frameMessage(Uint8List(0)), [0, 0, 0, 0]);
    });
  });

  group('MessageFramer', () {
    test('round-trips a single frame', () {
      final framer = MessageFramer();
      final out = framer.add(frameMessage(bytes([9, 8, 7])));
      expect(out, [
        [9, 8, 7]
      ]);
      expect(framer.pendingBytes, 0);
    });

    test('reassembles a frame fed one byte at a time', () {
      final framer = MessageFramer();
      final frame = frameMessage(bytes(List.generate(100, (i) => i % 256)));
      final out = <Uint8List>[];
      for (final b in frame) {
        out.addAll(framer.add([b]));
      }
      expect(out.length, 1);
      expect(out.single, List.generate(100, (i) => i % 256));
    });

    test('extracts two frames arriving in one chunk', () {
      final framer = MessageFramer();
      final chunk = BytesBuilder()
        ..add(frameMessage(bytes([1])))
        ..add(frameMessage(bytes([2, 2])));
      final out = framer.add(chunk.toBytes());
      expect(out, [
        [1],
        [2, 2]
      ]);
    });

    test('handles a frame split across three chunks', () {
      final framer = MessageFramer();
      final frame = frameMessage(bytes([5, 6, 7, 8, 9]));
      expect(framer.add(frame.sublist(0, 2)), isEmpty);
      expect(framer.add(frame.sublist(2, 6)), isEmpty);
      final out = framer.add(frame.sublist(6));
      expect(out, [
        [5, 6, 7, 8, 9]
      ]);
    });

    test('two frames where the second is partial, then completed', () {
      final framer = MessageFramer();
      final f1 = frameMessage(bytes([1, 1]));
      final f2 = frameMessage(bytes([2, 2, 2]));
      final joined = BytesBuilder()
        ..add(f1)
        ..add(f2.sublist(0, 3));
      expect(framer.add(joined.toBytes()), [
        [1, 1]
      ]);
      expect(framer.add(f2.sublist(3)), [
        [2, 2, 2]
      ]);
    });

    test('zero-length frame is delivered', () {
      final framer = MessageFramer();
      expect(framer.add(frameMessage(Uint8List(0))), [<int>[]]);
    });

    test('oversize length is rejected and buffer reset', () {
      final framer = MessageFramer(maxFrameBytes: 16);
      final evil = frameMessage(bytes(List.filled(17, 0)));
      expect(() => framer.add(evil), throwsA(isA<FramingException>()));
      expect(framer.pendingBytes, 0);
      // Framer is usable again after reset-on-error.
      expect(framer.add(frameMessage(bytes([1]))), [
        [1]
      ]);
    });

    test('survives heavy fragmentation of many messages', () {
      final framer = MessageFramer();
      final all = BytesBuilder();
      for (var i = 0; i < 500; i++) {
        all.add(frameMessage(bytes([i % 256, (i * 7) % 256])));
      }
      final blob = all.toBytes();
      final out = <Uint8List>[];
      // Feed in ragged 3-byte chunks.
      for (var i = 0; i < blob.length; i += 3) {
        out.addAll(framer.add(
            blob.sublist(i, i + 3 > blob.length ? blob.length : i + 3)));
      }
      expect(out.length, 500);
      expect(out[499], [499 % 256, (499 * 7) % 256]);
    });
  });
}
