import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/widgets/resettable_slider.dart';

void main() {
  testWidgets('slider gestures never drag the surrounding vertical scroll view', (tester) async {
    final scroll = ScrollController();
    var value = .3;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
      builder: (context, setState) => SingleChildScrollView(
        controller: scroll,
        child: Column(children: [
          const SizedBox(height: 100),
          ResettableSlider(value: value, defaultValue: .3,
            onChanged: (v) => setState(() => value = v)),
          const SizedBox(height: 1000, width: double.infinity, key: ValueKey('scroll area')),
        ]),
      ),
    ))));
    final slider = find.byType(Slider);
    await tester.drag(slider, const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    final before = value;
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(30, -4));
    await tester.pump();
    await gesture.moveBy(const Offset(100, -40));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(value, greaterThan(before));
    expect(scroll.offset, 0);
    await tester.dragFrom(const Offset(200, 300), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
    scroll.dispose();
  });

  testWidgets('double tap restores specified default and commits it', (tester) async {
    var value = .8;
    final completed = <double>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
      builder: (context, setState) => ResettableSlider(
        value: value, defaultValue: .25,
        onChanged: (v) => setState(() => value = v),
        onChangeEnd: completed.add,
      ),
    ))));
    final slider = find.byType(Slider);
    await tester.tap(slider);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(slider);
    await tester.pump(const Duration(milliseconds: 350));
    expect(value, .25);
    expect(completed, [.25]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('drag still changes value and disabled sliders do not reset', (tester) async {
    var value = .5;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
      builder: (context, setState) => ResettableSlider(
        value: value, defaultValue: .1,
        onChanged: (v) => setState(() => value = v),
      ),
    ))));
    await tester.drag(find.byType(Slider), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(value, greaterThan(.5));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ResettableSlider(
      value: .6, defaultValue: .1, onChanged: null,
    ))));
    await tester.tap(find.byType(Slider));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byType(Slider));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider)).value, .6);
  });
}
