import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/merge_settings.dart';
import 'package:hdrer_studio/widgets/merge_settings_dialog.dart';
import 'package:hdrer_studio/widgets/result_viewer.dart';

void main() {
  test('settings round-trip, defaults, and cache keys', () {
    const defaults = MergeSettings();
    final tuned = defaults.copyWith(localStrength: .5, motionTolerance: 1.5,
      feather: false, outputEv: 1);
    final restored = MergeSettings.fromJson(tuned.toJson());
    expect(restored.nativeConfig, '0.5 1.5 0 1.0\n');
    expect(MergeSettings.fromJson(null).nativeConfig, defaults.nativeConfig);
    expect(MergeSettings.fromJson({'localStrength': 3}).localStrength, 1);
    expect(tuned.registrationKey, isNot(defaults.registrationKey));
    expect(tuned.copyWith(outputEv: 2).registrationKey, tuned.registrationKey);
    expect(tuned.copyWith(outputEv: 2).renderKey, tuned.renderKey);
    expect(tuned.copyWith(radianceEv: 2).renderKey, isNot(tuned.renderKey));
    expect(tuned.copyWith(radianceEv: 2).registrationKey, tuned.registrationKey);
    expect(MergeSettings.fromJson(tuned.copyWith(radianceEv: 1.5).toJson()).radianceEv, 1.5);
  });

  test('each angle has independent algorithm and geometry; panorama EV is shared', () {
    const first = MergeSettings(algorithm: MergeAlgorithm.consensus, localStrength: .5, outputEv: 2);
    const second = MergeSettings(algorithm: MergeAlgorithm.staticHdr, outputEv: -2);
    expect(MergeSettings.fromJson(first.toJson()).algorithm, MergeAlgorithm.consensus);
    expect(MergeSettings.fromJson(second.toJson()).algorithm, MergeAlgorithm.staticHdr);
    expect(encodeBracketSettings([first, second], .5), '2 0.5\n0.5 1.0 1 1\n1.0 1.0 1 2\n');
    expect(first.copyWith(algorithm: MergeAlgorithm.reference).registrationKey, first.registrationKey);
    expect(first.copyWith(algorithm: MergeAlgorithm.reference).renderKey, isNot(first.renderKey));
    expect(encodeBracketSettings([first.copyWith(outputEv: -3), second], .5),
      encodeBracketSettings([first, second], .5));
  });

  test('compositing mode selection is independent from HDR algorithms', () {
    const a = MergeSettings(algorithm: MergeAlgorithm.additive, outputEv: -1);
    const b = MergeSettings(algorithm: MergeAlgorithm.screen);
    expect(a.algorithm.isHdr, isFalse);
    expect(a.algorithm.stackMode, 3);
    expect(MergeAlgorithm.fromStack(1), MergeAlgorithm.majority);
    expect(MergeSettings.fromJson(a.toJson()).algorithm, MergeAlgorithm.additive);
    expect(encodeStackSettings(a), '1.0 1.0 -1.0\n');
    expect(encodeCompositeSettings([a, b], 0), '2 0.0\n1.0 1.0 3\n1.0 1.0 8\n');
  });

  testWidgets('settings reset and apply only on confirmation', (tester) async {
    MergeSettings? result;
    final initial = const MergeSettings(outputEv: 2, feather: false);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => TextButton(
        onPressed: () async { result = await showMergeSettings(context, initial); },
        child: const Text('Open'),
      ),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Restore defaults'));
    await tester.tap(find.text('Restore defaults'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply settings'));
    await tester.pumpAndSettle();
    expect(result?.nativeConfig, const MergeSettings(outputEv: 2).nativeConfig);
  });

  testWidgets('comparison has two linked zoom controllers', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ResultViewer(
      path: '/missing/result.png', title: 'Angle 2',
      originals: ['/missing/frame.png'], initialCompare: true,
    )));
    await tester.pump();
    expect(find.text('Original 1'), findsOneWidget);
    expect(find.text('Current result'), findsOneWidget);
    final panes = tester.widgetList<InteractiveViewer>(find.byType(InteractiveViewer)).toList();
    expect(panes.length, 2);
    panes.first.transformationController!.value = Matrix4.diagonal3Values(2, 2, 1);
    expect(panes.last.transformationController!.value.getMaxScaleOnAxis(), 2);
    await tester.tap(find.byTooltip('Fit to screen'));
    await tester.pump();
    expect(panes.first.transformationController!.value.getMaxScaleOnAxis(), 1);
    expect(panes.last.transformationController!.value.getMaxScaleOnAxis(), 1);
    await tester.tap(find.byTooltip('Comparison mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Single result'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });
}
