import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/pro_camera.dart';

void previewFitTests() {
  group('fitPreviewSize', () {
    test('width-bound: full width, height from aspect', () {
      final size = fitPreviewSize(const Size(360, 600), 0.75);
      expect(size.width, 360);
      expect(size.height, 480);
    });

    test('height-bound: full height, width from aspect', () {
      final size = fitPreviewSize(const Size(360, 300), 0.75);
      expect(size.height, 300);
      expect(size.width, 225);
    });

    test('landscape aspect in a wide region', () {
      final size = fitPreviewSize(const Size(800, 360), 4 / 3);
      expect(size.width, 480);
      expect(size.height, 360);
    });

    test('degenerate inputs fall back to available size', () {
      expect(fitPreviewSize(const Size(360, 600), 0), const Size(360, 600));
      expect(fitPreviewSize(Size.zero, 0.75), Size.zero);
    });
  });

  group('clampToPreview', () {
    const size = Size(360, 480);

    test('keeps an interior point unchanged', () {
      expect(clampToPreview(const Offset(100, 120), size),
          const Offset(100, 120));
    });

    test('clamps corners so the 56dp reticle stays inside', () {
      expect(clampToPreview(Offset.zero, size), const Offset(28, 28));
      expect(clampToPreview(const Offset(9999, 9999), size),
          const Offset(332, 452));
      expect(clampToPreview(const Offset(-50, 240), size),
          const Offset(28, 240));
    });

    test('tiny previews clamp to the center instead of inverting', () {
      final clamped = clampToPreview(const Offset(100, 100), const Size(40, 30));
      expect(clamped.dx, 20);
      expect(clamped.dy, 15);
    });
  });
}


void referenceChromeTests() {
  group('rearZoomOptions', () {
    Map<String, Object?> cam(String id, String facing, double focal) => {
          'id': id,
          'facing': facing,
          'focalLengthsMm': [focal],
        };

    test('labels by ratio to the median rear focal', () {
      final options = rearZoomOptions([
        cam('0', 'rear', 2.0),
        cam('1', 'rear', 4.0),
        cam('2', 'rear', 8.0),
        cam('3', 'front', 3.0),
      ]);
      expect(options.map((o) => o.id).toList(), ['0', '1', '2']);
      expect(options.map((o) => o.label).toList(), ['0.5x', '1x', '2x']);
    });

    test('single rear camera yields no pill', () {
      expect(rearZoomOptions([cam('0', 'rear', 4.7), cam('1', 'front', 3.0)]),
          isEmpty);
    });

    test('duplicate focals dedupe to one segment', () {
      final options = rearZoomOptions([
        cam('0', 'rear', 4.7),
        cam('1', 'rear', 4.72),
        cam('2', 'rear', 9.4),
      ]);
      expect(options.length, 2);
      // Upper-median focal is the main lens: 4.7/9.4 = 0.5x, 9.4 = 1x.
      expect(options.map((o) => o.label).toList(), ['0.5x', '1x']);
    });
  });

  testWidgets('capture shutter fires and shows the frame-count badge',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: buildCaptureShutter(
          busy: false,
          enabled: true,
          count: 3,
          onPressed: () => taps++,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.byType(InkWell).first);
    expect(taps, 1);
  });

  testWidgets('mode pill reports taps and shows its label', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: buildModePill(
          label: 'MANUAL · DNG',
          open: false,
          onTap: () => taps++,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('MANUAL · DNG'), findsOneWidget);
    await tester.tap(find.text('MANUAL · DNG'));
    expect(taps, 1);
  });
}

void main() {
  testWidgets('focus reticle mounts inside a Stack without ParentData errors',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Stack(children: [buildFocusReticle(const Offset(80, 60))]),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final box = tester.getSize(find.byType(Container).last);
    expect(box.width, 56);
    expect(box.height, 56);
    final positioned = tester.widget<Positioned>(find.byType(Positioned));
    expect(positioned.left, 52);
    expect(positioned.top, 32);
  });

  testWidgets('exposure switch mounts in a Stack below the HUD row',
      (tester) async {
    var changed = '';
    await tester.pumpWidget(MaterialApp(
      home: Stack(children: [
        buildExposureSwitch(
          selected: 'manual',
          busy: false,
          single: true,
          avEnabled: true,
          tvAutoEnabled: true,
          onChanged: (m) => changed = m,
        ),
        buildActualExposureChip('1/125 s · ISO 250'),
      ]),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Manual'), findsOneWidget);
    expect(find.text('Metered 1/125 s · ISO 250'), findsOneWidget);
    await tester.tap(find.text('Tv'));
    expect(changed, 'tv');
  });

  previewFitTests();
  referenceChromeTests();
}
