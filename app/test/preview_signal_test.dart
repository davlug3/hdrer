import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/preview_signal.dart';

void main() {
  test('RGB and luma scope bins use actual preview samples', () {
    final f = PreviewSignal.analyze(2, 2, Uint8List.fromList([
      0,0,0, 255,255,255, 255,0,0, 0,0,255,
    ]));
    for (final h in f.histogram) {
      expect(h.reduce((a,b) => a+b), 4);
    }
    for (final w in f.waveform) {
      expect(w.reduce((a,b) => a+b), 4);
    }
    expect(f.histogram[3][0], 1);
    expect(f.histogram[3][63], 1);
    expect(f.histogram[0][63], 2);
    expect(f.waveform[3][0], 1);
    expect(f.waveform[3][63*64+32], 1);
    expect(f.vectorscope.reduce((a,b) => a+b), 4);
    expect(f.vectorscope[32*64+32], 2);
    expect(f.highlightPercent, 75);
    expect(f.shadowPercent, 25);
    expect(f.zebra(1, 235), isTrue);
    expect(f.zebra(2, 235), isFalse);
    expect(f.luma[2], 54);
  });

  test('edge response differentiates a flat field and a step', () {
    final flat = PreviewSignal.analyze(3,3,Uint8List(27));
    expect(flat.edge.every((x) => x==0), isTrue);
    final step = PreviewSignal.analyze(3,3,Uint8List.fromList([
      for (var i=0;i<9;i++) ...List.filled(3,i%3==2?255:0),
    ]));
    expect(step.edge[4], greaterThan(100));
  });

  test('invalid payloads and unsupported signals are rejected', () {
    expect(() => PreviewSignal.analyze(0,1,Uint8List(0)), throwsFormatException);
    expect(() => PreviewSignal.analyze(161,1,Uint8List(483)), throwsFormatException);
    expect(() => PreviewSignal.analyze(2,2,Uint8List(3)), throwsFormatException);
    expect(() => PreviewSignal.fromMap({'width':1,'height':1,'rgb':Uint8List(3),'signal':'raw'}), throwsFormatException);
    expect(PreviewSignal.fromMap({'width':1,'height':1,'rgb':Uint8List(3),'signal':'preview-rgb8'}).luma.single,0);
  });
}
