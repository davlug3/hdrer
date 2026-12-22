import 'dart:io';
import 'package:hdrer_studio/studio_workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/studio_workflow_models.dart';
import 'package:hdrer_studio/studio_render.dart';
import 'package:hdrer_studio/stage_manager.dart';

ImportedPhotoItem photo(String path, [String label = unassigned]) =>
    ImportedPhotoItem(
      path: path,
      angleLabel: label,
      exposureLabel: 'From metadata',
    );

void main() {
  test('storage estimate accounts for RAW buffers and only unfinished checkpoints', () {
    final fresh = estimateRenderBytes([12000000, 12000000], [5, 5],
      raw: true, completed: 0, through: 4);
    final seeded = estimateRenderBytes([12000000, 12000000], [5, 5],
      raw: true, completed: 2, through: 4);
    final jpeg = estimateRenderBytes([12000000, 12000000], [5, 5],
      raw: false, completed: 0, through: 4);
    expect(fresh, greaterThan(seeded));
    expect(fresh, greaterThan(jpeg));
    expect(estimateRenderBytes([12000000], [5], raw: true, completed: 5, through: 4), 0);
  });

  test('merge rerun rebuilds compacted earlier registration checkpoints', () async {
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    var done = 5;
    final stages = <int>[];
    final pipeline = StagePipeline(temp.path, isRaw: true);
    pipeline.invalidateCheckpoint(2);
    await pipeline.runCheckpoint(2, (_) {},
      completed: (_) async => done,
      reset: (_, stage) async { expect(stage, 2); done = 0; },
      run: (_, stage, progress) async { stages.add(stage); done++; });
    expect(stages, [0, 1, 2]);
    expect(done, 3);
  });
  test('cache rejects truncated RAW registration and accepts a valid reference', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/size.txt').writeAsString('2 1 0');
    await Directory('${dir.path}/0').create();
    for (final entry in {'mask.u8':2, 'bgr.u8':6, 'linear.f32':24, 'coverage.u8':2}.entries) {
      await File('${dir.path}/0/${entry.key}').writeAsBytes(List.filled(entry.value, 0));
    }
    expect(await registrationReady(dir.path, 1, raw: true), isTrue);
    await File('${dir.path}/0/linear.f32').writeAsBytes([0]);
    expect(await registrationReady(dir.path, 1, raw: true), isFalse);
  });
  test('durable originals and ordered edits survive sandbox relocation', () async {
    final parent = await Directory.systemTemp.createTemp();
    addTearDown(() => parent.delete(recursive: true));
    final source = await File('${parent.path}/a.dng').writeAsString('sensor');
    final w = StudioWorkspace(await Directory('${parent.path}/old').create());
    final paths = await w.copySources([source.path]);
    await source.delete();
    final p = ImportedPhotoItem(path: paths.single, angleLabel: 'Angle 2',
      exposureLabel: '-1 EV', adjustments: PhotoAdjustments(warmth: 0.2));
    final edited = p.withAdjustments(PhotoAdjustments(warmth: .2,
        rgbCurveB: .3, levelsGamma: 2.2, cropEnabled: true, cropWidth: .7));
    await Future.wait([w.save({'photo': null}), w.save({'photo': w.photo(edited)})]);
    final moved = StudioWorkspace(await w.folder.rename('${parent.path}/new'));
    final restored = moved.decodePhoto((await moved.read())['photo']);
    expect(restored.angleLabel, 'Angle 2');
    expect(restored.adjustments.warmth, 0.2);
    expect(restored.adjustments.rgbCurveB, .3);
    expect(restored.adjustments.levelsGamma, 2.2);
    expect(restored.adjustments.cropEnabled, true);
    expect(restored.adjustments.cropWidth, .7);
    expect(restored.adjustmentHistory.single.values, p.adjustments.values);
    expect(await File(restored.path).readAsString(), 'sensor');
    expect(() => moved.resolve('../other'), throwsFormatException);
  });

  test('single photos require explicit direct mode and multiple views', () {
    final photos = [for (final p in ['a','b']) ImportedPhotoItem(
      path: p, angleLabel: unassigned, exposureLabel: 'auto')];
    final groups = [['a'],['b']];
    expect(RenderPlan(groups,photos,method:3).groups, groups);
    expect(() => RenderPlan(groups,photos,method:1), throwsFormatException);
    expect(() => RenderPlan([groups.first],photos,method:4), throwsFormatException);
  });
  test(
    'unknown files stay unassigned and do not receive invented EV values',
    () {
      final list = [
        photo('IMG_0001.dng'),
        photo('shot002.nef'),
        photo('pos-3_+1ev.dng'),
      ];
      autoOrganizePhotos(list);
      expect(list.map((p) => p.angleLabel), [
        unassigned,
        unassigned,
        'Angle 3',
      ]);
      expect(inferExposureLabel('IMG_0001.jpg', 10), 'From metadata');
      expect(inferExposureLabel('pos-3_+1ev.dng', 0), '+1 EV');
      expect(() => organizedGroups(list), throwsFormatException);
    },
  );
  test(
    'preserve reviewed assignments, exclude omitted duplicates, reject ambiguous matches',
    () {
      final list = [
        photo('a', 'Angle 7'),
        photo('b'),
        photo('c'),
        photo('d'),
        photo('duplicate'),
      ];
      const clusters = [
        ['a', 'b'],
        ['c', 'd'],
      ];
      applyAnalysis(list, clusters, ambiguous: 1);
      expect(list[1].angleLabel, unassigned);
      expect(list.last.angleLabel, excluded);
      applyAnalysis(list, clusters, ambiguous: 0);
      expect(organizedGroups(list).map((g) => g.photoPaths), clusters);
      expect(list[1].angleLabel, 'Angle 7');
      expect(list[2].angleLabel, 'Angle 1');
    },
  );
  test('manual labels are stable and invalid groups block rendering', () {
    final list = [photo('angle2.jpg', 'Angle 3'), photo('b', 'Angle 3')];
    autoOrganizePhotos(list);
    expect(list.first.angleLabel, 'Angle 3');
    expect(() => organizedGroups([list.first]), throwsFormatException);
    expect(
      () => organizedGroups([list.first, list.first]),
      throwsFormatException,
    );
    expect(
      () => organizedGroups([photo('a', excluded)]),
      throwsFormatException,
    );
  });
  test('HDR never defaults to SDR. Group order determines per-frame edits', () {
    final a = photo('a', 'Angle 2'), b = photo('b', 'Angle 1');
    final c = photo('c', 'Angle 1'), d = photo('d', 'Angle 2');
    final inputs = [a, b, c, d];
    final groups = organizedGroups(inputs).map((g) => g.photoPaths).toList();
    expect(encodeEdits(groups, inputs), isNull);
    d.adjustments.exposureEv = 1;
    b.adjustments.warmth = .5;
    final plan = RenderPlan(groups, inputs, method: 2);
    expect(plan.stack, -1);
    expect(plan.projection, -1);
    final rows = plan.edits!.trim().split('\n').skip(1)
        .map((row) => row.split(' ').map(double.parse).toList()).toList();
    final identity = List<double>.filled(34, 0);
    for (final index in [26, 27, 31, 32]) {
      identity[index] = 1;
    }
    expect(rows, [
      identity,
      [...identity]..[0] = 1,
      [...identity]..[18] = .5,
      identity,
    ]);
    expect(
      () => RenderPlan(groups, inputs, method: 1, stack: 0),
      throwsFormatException,
    );
    expect(RenderPlan([groups.first], inputs, method: 1, stack: 0).stack, 0);
  });
  test(
    'resume verifies every stage, master and preview, with no input fallback',
    () async {
      final temp = await Directory.systemTemp.createTemp('render-test');
      addTearDown(() => temp.delete(recursive: true));
      var done = 1;
      final calls = <int>[];
      Future<String> run() => finishRender(
        temp.path,
        (_) {},
        hdr: true,
        completed: (_) async => done,
        run: (_, stage, report) async {
          calls.add(stage);
          done++;
        },
        pipeline: StagePipeline(temp.path),
      );
      await expectLater(run(), throwsStateError);
      expect(calls, [1, 2, 3, 4]);
      final preview = File('${temp.path}/preview/preview.png');
      await preview.create(recursive: true);
      await preview.writeAsBytes([1]);
      final master = File('${temp.path}/master/panorama.hdr');
      await master.create(recursive: true);
      await expectLater(run(), throwsStateError);
      await master.writeAsBytes([1]);
      expect(await run(), preview.path);
      calls.clear();
      done = 2;
      await expectLater(
        finishRender(
          temp.path,
          (_) {},
          hdr: true,
          completed: (_) async => done,
          run: (_, stage, report) async {
            calls.add(stage);
          },
          pipeline: StagePipeline(temp.path),
        ),
        throwsStateError,
      );
      expect(calls, [2]);
      await File('${temp.path}/.flutter-cancel').create();
      await expectLater(run(), throwsStateError);
    },
  );
}
