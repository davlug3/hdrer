import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/pro_camera.dart';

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
}
