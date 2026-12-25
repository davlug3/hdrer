import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/development_settings.dart';
import 'package:hdrer_studio/studio_workflow_models.dart';
import 'package:hdrer_studio/studio_workspace.dart';
import 'package:hdrer_studio/widgets/develop_dialog.dart';
import 'package:hdrer_studio/widgets/batch_presets.dart';
import 'package:hdrer_studio/widgets/organize_modal.dart';

void main() {
  test('v3 points and masks persist and selectively copy across shots', () {
    final g=Grade.neutral.withLine(0,[0,0,.3,.5,1,1]).withLayers([
      [4,1,0,.5,.5,.04,.3,0,.5,1,1,0,0,0,0,0,1,.4,.6,.04],
    ]);
    final edit=DevelopmentSettings(ev:2,grade:g);
    final restored=DevelopmentSettings.parse(edit.nativeRecipe);
    expect(restored.grade.encoded,g.encoded);
    expect(DevelopmentSettings.fromJson(edit.toJson()).nativeRecipe,edit.nativeRecipe);
    expect(()=>DevelopmentSettings.parse('${edit.nativeRecipe} 9'),throwsFormatException);
    final photo=ImportedPhotoItem(path:'a',angleLabel:'Angle 1',exposureLabel:'0',
      rendition:const DevelopmentSettings(contrast: .3));
    final applied=copySections(photo,restored,null,{'Curves','Masks'},.5);
    expect(applied.rendition.grade.layers.first[9],.5);
    expect(applied.rendition.grade.lines.first[3],.4);
    expect(applied.rendition.contrast,.3);
    expect(photo.rendition.grade.layers,isEmpty);
  });

  testWidgets('full-width slider, modal reset and mask undo', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DevelopDialog(
      title:'Edit', initial:DevelopmentSettings(ev:2))));
    expect(tester.getSize(find.byType(Slider).first).width,greaterThan(730));
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }
    await tap(find.byKey(const ValueKey('type-Exposure')));
    await tap(find.text('Reset'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value,0);
    await tap(find.text('Masks'));
    await tap(find.byTooltip('Add mask'));
    await tap(find.text('Radial'));
    expect(find.text('Opacity'),findsOneWidget);
    await tap(find.byTooltip('Undo'));
    expect(find.text('No masks yet'),findsOneWidget);
  });

  test('extended recipes survive native and workspace round trips', () {
    final value = DevelopmentSettings(ev: 9, contrast: 1.25,
      grade: Grade.neutral.change(1, 5).change(7, 2.5).change(38, -7).change(2, 1.5));
    expect(DevelopmentSettings.parse(value.nativeRecipe).nativeRecipe, value.nativeRecipe);
    expect(DevelopmentSettings.fromJson(value.toJson()).nativeRecipe, value.nativeRecipe);
    expect(() => Grade.neutral.change(1, 0), throwsFormatException);
  });

  testWidgets('typed EV expands the slider and recalls as an undoable preset', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const MaterialApp(home: DevelopDialog(
      title: 'Test', initial: DevelopmentSettings())));
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    final exposure = find.byKey(const ValueKey('type-Exposure'));
    await tap(exposure);
    await tester.enterText(find.byType(TextField), '9.25');
    await tap(find.text('Set'));
    expect(tester.widget<Slider>(find.byType(Slider).first).max, 9.25);
    await tap(find.byTooltip('Presets'));
    await tester.enterText(find.byType(TextField), 'Bright');
    await tap(find.text('Save current settings'));
    await tap(find.byTooltip('Undo'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 0);
    await tap(find.byTooltip('Presets'));
    await tap(find.text('Bright'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 9.25);
    await tap(find.byTooltip('Undo'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 0);
  });

  testWidgets('organizing photos keeps the input edits with each photo', (tester) async {
    final photos = [
      for (final i in [1, 2]) ImportedPhotoItem(path: '/frame$i.jpg',
        angleLabel: 'Angle 1', exposureLabel: '$i EV',
        rendition: DevelopmentSettings(ev: i.toDouble())),
    ];
    final rows = <String>[];
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      TextButton(child: const Text('Organize'), onPressed: () {
        Navigator.of(context).push(MaterialPageRoute<List<ImportedPhotoItem>>(
          builder: (_) => OrganizeModal(photos: photos, onStartAllAutomatic: (items) async {
            rows.addAll(items.map((item) => item.editRow));
          })));
      }))));
    await tester.tap(find.text('Organize'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use groups'));
    await tester.pumpAndSettle();
    expect(rows, photos.map((photo) => photo.editRow).toList());
  });

  test('input rows follow the bracket order and carry the editor recipe once', () {
    final a = ImportedPhotoItem(path: 'a', angleLabel: '1', exposureLabel: '0');
    final b = ImportedPhotoItem(path: 'b', angleLabel: '1', exposureLabel: '1');
    final groups = [['b', 'a']];
    expect(encodeEdits(groups, [a, b]), isNull);
    a.rendition = DevelopmentSettings(ev: 1, grade: Grade.neutral.change(16, -.4));
    final rows = encodeEdits(groups, [a, b])!.trim().split('\n');
    expect(rows, ['2', b.adjustments.values.join(' '), a.editRow]);
    expect(rows.last.split(' | ').last, a.rendition.nativeRecipe.trim());
    expect(a.copy().editRow, a.editRow);
    a.rendition = const DevelopmentSettings();
    expect(encodeEdits(groups, [a, b]), isNull);
  });

  test('grade v2 survives workspace, native serialization and photo copies', () {
    final grade = Grade.neutral.change(1, 1.3).change(25, .35).change(53, -.45);
    final edit = DevelopmentSettings(ev: 1, grade: grade);
    expect(edit.nativeRecipe.split(' '), hasLength(64));
    expect(DevelopmentSettings.parse(edit.nativeRecipe).nativeRecipe, edit.nativeRecipe);
    final workspace = StudioWorkspace(Directory('/project'));
    final original = ImportedPhotoItem(path: '/project/frame.dng', angleLabel: 'Angle 1',
      exposureLabel: '0 EV', rendition: edit);
    final copy = workspace.decodePhoto(workspace.photo(original)).copy()
      .withAdjustments(PhotoAdjustments(contrast: .4));
    expect(copy.rendition.nativeRecipe, edit.nativeRecipe);
    expect(original.adjustments.isModified, isFalse);
    expect(Grade.neutral.active, isFalse);
    expect(() => Grade.neutral.change(0, 1), throwsFormatException);
    expect(() => Grade.neutral.change(7, double.nan), throwsFormatException);
    expect(() => DevelopmentSettings.parse('2 0 0 0 0 0 0 0'), throwsFormatException);
  });

  testWidgets('editor changes, undoes, redoes and commits levels', (tester) async {
    DevelopResult? result;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => TextButton(onPressed: () async {
        result = await showDevelop(context, 'Angle 1', const DevelopmentSettings());
      }, child: const Text('Open')),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Levels'));
    await tester.pumpAndSettle();
    expect(find.text('Midtone gamma'), findsOneWidget);
    await tester.drag(find.byType(Slider).first, const Offset(120, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 0);
    await tester.tap(find.byTooltip('Redo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(result!.settings.grade.values.first, greaterThan(0));
  });
}
