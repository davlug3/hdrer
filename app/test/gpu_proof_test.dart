import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/display_settings.dart';
import 'package:hdrer_studio/widgets/gpu_proof.dart';

Uint8List packet(int w, int h, int hdr, int size) {
  final bytes = Uint8List(size);
  bytes.setRange(0, 4, [72, 71, 80, 49]);
  final header = ByteData.sublistView(bytes);
  header.setUint32(4, w, Endian.little);
  header.setUint32(8, h, Endian.little);
  header.setUint32(12, hdr, Endian.little);
  return bytes;
}
void main() {
  test('GPU proof packet rejects invalid texture sizes and flags', () {
    final parsed = GpuProofPacket.parse(packet(2, 3, 1, 64));
    expect(parsed.width, 2);
    expect(parsed.height, 3);
    expect(parsed.hdr, isTrue);
    expect(parsed.rgba.length, 48);
    for (final bad in [Uint8List(0), packet(0, 3, 1, 16),
      packet(1025, 3, 1, 16), packet(2, 3, 2, 64), packet(2, 3, 1, 63)]) {
      expect(() => GpuProofPacket.parse(bad), throwsFormatException);
    }
  });
  test('spatial tone operators stay on verified native path', () {
    expect(supportsShaderTone(ToneOperator.reinhard, hdr: true), isTrue);
    expect(supportsShaderTone(ToneOperator.filmic, hdr: true), isTrue);
    expect(supportsShaderTone(ToneOperator.aces, hdr: true), isTrue);
    expect(supportsShaderTone(ToneOperator.durand, hdr: true), isFalse);
    expect(supportsShaderTone(ToneOperator.local, hdr: true), isFalse);
    expect(supportsShaderTone(ToneOperator.drago, hdr: true), isFalse);
    expect(supportsShaderTone(ToneOperator.agx, hdr: true), isFalse);
    expect(supportsShaderTone(ToneOperator.acesRrtodt, hdr: true), isFalse);
    expect(supportsShaderTone(ToneOperator.local, hdr: false), isTrue);
    expect(supportsShaderTone(ToneOperator.agx, hdr: false), isTrue);
    expect(supportsShaderTone(ToneOperator.acesRrtodt, hdr: false), isTrue);
  });
}
