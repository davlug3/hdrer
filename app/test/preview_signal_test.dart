import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/widgets/preview_monitor.dart';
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
  testWidgets('histogram inset paints from samples, hides when unavailable or disabled',
      (tester) async {
    const channel = MethodChannel('test/hdrer-monitor');
    var available = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (!available) {
        return <Object?, Object?>{'scopeAvailable': false, 'reason': 'no scope'};
      }
      return <Object?, Object?>{
        'signal': 'preview-rgb8',
        'width': 2,
        'height': 1,
        'rgb': Uint8List.fromList([0, 0, 0, 255, 255, 255]),
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    late final Finder finalScope;
    Widget app(String key, bool enabled) => MaterialApp(
          home: Scaffold(
            body: PreviewHistogramInset(
                key: ValueKey(key), channel: channel, enabled: enabled),
          ),
        );

    finalScope = find.descendant(
        of: find.byType(PreviewHistogramInset),
        matching: find.byType(CustomPaint));
    // Unavailable from the start: nothing painted.
    available = false;
    await tester.pumpWidget(app('a', true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(finalScope, findsNothing);

    // Available: histogram paints.
    available = true;
    await tester.pumpWidget(app('b', true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    expect(finalScope, findsWidgets);

    // Disabled (capture in progress): hides immediately.
    await tester.pumpWidget(app('b', false));
    await tester.pump();
    expect(finalScope, findsNothing);
  });
}
