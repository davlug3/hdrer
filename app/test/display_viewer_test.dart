import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/display_settings.dart';
import 'package:hdrer_studio/widgets/result_viewer.dart';

void main() {
  test(
    'output space and transfer options prohibit invalid HDR combinations',
    () {
      expect(OutputSpace.values.length, 6);
      expect(ToneOperator.values.length, 8);
      expect(ToneOperator.agx.label, 'AgX');
      expect(ToneOperator.acesRrtodt.label, 'ACES RRT/ODT');
      for (final space in OutputSpace.values) {
        expect(space.transfers, contains(OutputTransfer.linear));
        expect(
          space.transfers.contains(OutputTransfer.pq),
          space == OutputSpace.rec2020,
        );
        expect(
          space.transfers.contains(OutputTransfer.hlg),
          space == OutputSpace.rec2020,
        );
      }
    },
  );
  testWidgets('result viewer opens metadata and switches comparison modes', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('hdrer-view-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/preview').createSync();
    Directory('${root.path}/master').createSync();
    File('${root.path}/master/panorama.hdr').writeAsStringSync('test only');
    final path = '${root.path}/preview/preview.png';
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2BQAAAAASUVORK5CYII=',
    );
    File(path).writeAsBytesSync(bytes);
    final reference = '${root.path}/reference.png';
    File(reference).writeAsBytesSync(bytes);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: ResultViewer(
            path: path,
            title: 'Test HDR',
            intermediates: [reference],
            renderer: (root, dest, ev, tone, channel, overlay, lut) async {
              File(dest).writeAsBytesSync(bytes);
              return DisplayStats(4000, 3000, 100, 0, 0, List.filled(256, 0));
            },
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    await tester.pumpAndSettle();
    expect(find.text('HDR source · sRGB SDR proof'), findsOneWidget);
    await tester.tap(find.byTooltip('Actual pixels (1:1)'));
    await tester.pump();
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer).first,
    );
    expect(
      viewer.transformationController!.value.getMaxScaleOnAxis(),
      greaterThan(1),
    );
    await tester.tap(find.byTooltip('Fit to screen'));
    await tester.pump();
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), 1);
    await tester.tap(find.byTooltip('Metadata'));
    await tester.pumpAndSettle();
    expect(find.text('Result metadata'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Comparison mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Side by side'));
    await tester.pumpAndSettle();
    expect(find.text('Compare with'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsNWidgets(2));
    await tester.tap(find.byTooltip('Comparison mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split view'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
