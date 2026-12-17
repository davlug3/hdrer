import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../development_settings.dart';
import '../display_settings.dart';
import '../native/engine.dart';

/// Bounded, read-only inspection texture; never an output or saved adjustment.
class GpuProofPacket {
  const GpuProofPacket(this.width, this.height, this.hdr, this.rgba);
  final int width, height;
  final bool hdr;
  final Uint8List rgba;
  static GpuProofPacket parse(Uint8List bytes) {
    if (bytes.length < 16 ||
        bytes[0] != 72 || bytes[1] != 71 || bytes[2] != 80 || bytes[3] != 49) {
      throw const FormatException('Invalid GPU proof texture');
    }
    final header = ByteData.sublistView(bytes);
    final w = header.getUint32(4, Endian.little);
    final h = header.getUint32(8, Endian.little);
    final hdr = header.getUint32(12, Endian.little);
    if (w < 1 || h < 1 || w > 1024 || h > 1024 || hdr > 1 ||
        bytes.length != 16 + w * h * 8) {
      throw const FormatException('Invalid GPU proof dimensions');
    }
    return GpuProofPacket(w, h, hdr == 1, Uint8List.sublistView(bytes, 16));
  }
}

bool supportsShaderTone(ToneOperator tone, {required bool hdr}) =>
    !hdr || tone == ToneOperator.reinhard || tone == ToneOperator.filmic || tone == ToneOperator.aces;

class GpuProof {
  GpuProof._(this.image, this.shader, this.width, this.height, this.hdr, this.development);
  final ui.Image image;
  final ui.FragmentShader shader;
  final int width, height;
  final bool hdr;
  final DevelopmentSettings development;

  static Future<GpuProof> load(String root) async {
    final program = await ui.FragmentProgram.fromAsset('shaders/live_proof.frag');
    final scratch = await Directory.systemTemp.createTemp('hdrer-gpu-proof-');
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    ui.FragmentShader? shader;
    try {
      final path = '${scratch.path}/proof.rgba';
      await Engine.gpuProof(root, path);
      final file = File(path);
      if (await file.length() > 16 + 1024 * 1024 * 8) {
        throw const FormatException('GPU proof exceeds texture budget');
      }
      final packet = GpuProofPacket.parse(await file.readAsBytes());
      final development = DevelopmentSettings.readOrLegacy(root);
      buffer = await ui.ImmutableBuffer.fromUint8List(packet.rgba);
      descriptor = ui.ImageDescriptor.raw(buffer, width: packet.width * 2,
        height: packet.height, pixelFormat: ui.PixelFormat.rgba8888);
      codec = await descriptor.instantiateCodec();
      final frame = await codec.getNextFrame();
      image = frame.image;
      shader = program.fragmentShader();
      shader.setImageSampler(0, image);
      final result = GpuProof._(image, shader, packet.width, packet.height, packet.hdr, development);
      image = null;
      shader = null;
      return result;
    } finally {
      shader?.dispose();
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
      try { await scratch.delete(recursive: true); } catch (_) {}
    }
  }

  void dispose() {
    shader.dispose();
    image.dispose();
  }
}

class GpuProofPainter extends CustomPainter {
  const GpuProofPainter(this.proof, this.ev, this.tone);
  final GpuProof proof;
  final double ev;
  final ToneOperator tone;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final fitted = applyBoxFit(BoxFit.contain,
      Size(proof.width.toDouble(), proof.height.toDouble()), size);
    final rect = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    if (rect.isEmpty) return;
    final s = proof.shader;
    final d = proof.development;
    s.setFloat(0, rect.width);
    s.setFloat(1, rect.height);
    s.setFloat(2, proof.width.toDouble());
    s.setFloat(3, proof.height.toDouble());
    s.setFloat(4, ev);
    s.setFloat(5, proof.hdr ? 1 : 0);
    s.setFloat(6, tone.index.toDouble());
    s.setFloat(7, d.contrast);
    s.setFloat(8, d.highlights);
    s.setFloat(9, d.shadows);
    s.setFloat(10, d.whites);
    s.setFloat(11, d.blacks);
    canvas.save();
    canvas.translate(rect.left, rect.top);
    canvas.drawRect(Offset.zero & rect.size, Paint()..shader = s);
    canvas.restore();
  }
  @override
  bool shouldRepaint(covariant GpuProofPainter oldDelegate) =>
      oldDelegate.proof != proof || oldDelegate.ev != ev || oldDelegate.tone != tone;
}
