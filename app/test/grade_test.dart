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
  testWidgets('editor restores per-target drafts and Cancel discards them', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Widget editor(String id) => MaterialApp(home: DevelopDialog(key: ValueKey(id),
      title:'Edit', initial:const DevelopmentSettings(), prefs:prefs, draftKey:id));
    await tester.pumpWidget(editor('one'));
    await tester.drag(find.byType(Slider).first, const Offset(100,0));
    await tester.pump(const Duration(milliseconds:500));
    final value = tester.widget<Slider>(find.byType(Slider).first).value;
    expect(value, greaterThan(0));
    expect(prefs.getString('one'),isNotNull);
    await tester.pumpWidget(editor('two'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value,0);
    await tester.pumpWidget(editor('one'));
    expect(tester.widget<Slider>(find.byType(Slider).first).value,value);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(prefs.containsKey('one'),isFalse);
  });

  test('combined masks round trip, remap on deletion and preserve preset geometry', () {
    final radial=<double>[0,1,0,.5,.5,.3,.3,0,.5,1,1,0,0,0,0,0,1];
    final g=Grade.neutral.withLayers([radial,Grade.qualifier],links:[-1,2]);
    final settings=DevelopmentSettings(grade:g);
    expect(settings.nativeRecipe.startsWith('4 '),isTrue);
    expect(DevelopmentSettings.parse(settings.nativeRecipe).grade.maskLinks,[-1,2]);
    expect(DevelopmentSettings.fromJson(settings.toJson()).nativeRecipe,settings.nativeRecipe);
    expect(g.change(7,.5).maskLinks,[-1,2]);
    expect(g.removeLayer(0).link(0),-1);
    expect(g.removeLayer(1).combined,isFalse);
    expect(()=>g.withLayers(g.layers,links:[3,2]),throwsFormatException);
    final photo=ImportedPhotoItem(path:'a',angleLabel:'Angle 1',exposureLabel:'0');
    final copied=copySections(photo,settings,null,{'Masks'},.5).rendition.grade;
    expect(copied.maskLinks,[-1,2]);
    expect(copied.layers[0][9],.5);
    expect(copied.layers[1][9],1);
    expect(copySections(photo,settings,null,{'Light'},1).rendition.grade.combined,isFalse);
  });


  test('HSL qualifiers survive preset and workspace round trips', () {
    final a=[...Grade.qualifier]..[20]=2.0..[28]=.1;
    final settings=DevelopmentSettings(grade:Grade.neutral.withLayers([a]));
    expect(DevelopmentSettings.parse(settings.nativeRecipe).grade.layers.single,a);
    expect(DevelopmentSettings.fromJson(settings.toJson()).grade.layers.single,a);
    final broken=[...a]..[18]=.7..[19]=.7;
    expect(()=>Grade.parse(Grade.neutral.withLayers([broken]).encoded),throwsFormatException);
  });
  testWidgets('visible Add mask opens HSL qualifier and matte controls', (tester) async {
    await tester.pumpWidget(const MaterialApp(home:DevelopDialog(title:'Edit',initial:DevelopmentSettings())));
    Future<void> tap(String text) async {
      await tester.tap(find.text(text).first);
      await tester.pumpAndSettle();
    }
    await tap('Masks');
    await tap('Add mask');
    await tap('HSL qualifier');
    expect(find.text('Pick color'),findsOneWidget);
    expect(find.text('Add sample'),findsOneWidget);
    await tap('Matte');
    expect(find.text('Hue center'),findsOneWidget);
  });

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

  test('color wheels and film survive v5 native recipe round trip', () {
    final graded = Grade.neutral.withWheels(
        [0.5, 0, -0.25, 0.1, 0, 0, 0, 0.2, 0], 0.4, 0.25);
    final settings = DevelopmentSettings(grade: graded, ev: 1);
    expect(settings.nativeRecipe.startsWith('5 '), isTrue);
    final parsed = DevelopmentSettings.parse(settings.nativeRecipe);
    expect(parsed.grade.wheels[0], 0.5);
    expect(parsed.grade.wheels[2], -0.25);
    expect(parsed.grade.wheels[7], 0.2);
    expect(parsed.grade.film, [0.4, 0.25]);
    expect(parsed.nativeRecipe, settings.nativeRecipe);
    // JSON workspace round trip preserves wheels too.
    expect(DevelopmentSettings.fromJson(settings.toJson()).grade.film, [0.4, 0.25]);
    // Out-of-range wheels are rejected, never clamped silently.
    expect(() => Grade.neutral.withWheels([2, 0, 0, 0, 0, 0, 0, 0, 0], 0, 0),
        throwsFormatException);
    expect(() => Grade.neutral.withWheels(List.filled(9, 0.0), 2, 0),
        throwsFormatException);
    // Neutral wheels keep the legacy version (no v5 upgrade churn).
    expect(const DevelopmentSettings().nativeRecipe.startsWith('1 '), isTrue);
  });

  test('heal spots survive v6 native recipe round trip', () {
    final graded = Grade.neutral.withHealSpots([
      [0.75, 0.5, 0.1, 0.25, 0.5],
      [0.2, 0.8, 0.05, 0.6, 0.3],
    ]);
    final settings = DevelopmentSettings(grade: graded, ev: 1);
    expect(settings.nativeRecipe.startsWith('6 '), isTrue);
    final parsed = DevelopmentSettings.parse(settings.nativeRecipe);
    expect(parsed.grade.healSpots.length, 2);
    expect(parsed.grade.healSpots[0], [0.75, 0.5, 0.1, 0.25, 0.5]);
    expect(parsed.grade.healSpots[1], [0.2, 0.8, 0.05, 0.6, 0.3]);
    expect(parsed.nativeRecipe, settings.nativeRecipe);
    // Wheels + heal together also round trip (v6 carries both blocks).
    final both = graded.withWheels([0.5, 0, 0, 0, 0, 0, 0, 0, 0], 0.3, 0);
    final parsedBoth = DevelopmentSettings.parse(
        DevelopmentSettings(grade: both).nativeRecipe);
    expect(parsedBoth.grade.wheels[0], 0.5);
    expect(parsedBoth.grade.healSpots.length, 2);
    expect(() => Grade.neutral.withHealSpots([
          [0.5, 0.5, 0.001, 0.5, 0.5]
        ]), throwsFormatException);
    expect(() => Grade.neutral.withHealSpots([
          [1.5, 0.5, 0.1, 0.5, 0.5]
        ]), throwsFormatException);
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
