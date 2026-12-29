import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/stage_manager.dart';

void main() {
  group('native checkpoint pipeline', () {
    test('all five checkpoints run exactly once, then reuse on resume', () async {
      final p = StagePipeline('/not-a-real-project');
      var done = 0;
      final calls = <int>[];
      final progress = <double>[];
      Future<void> execute(String path, int stage, void Function(double) report) async {
        expect(stage, done);
        calls.add(stage);
        report(.5);
        done++;
      }
      await p.runAll(progress.add, completed: (_) async => done, run: execute);
      expect(calls, [0, 1, 2, 3, 4]);
      expect(progress.last, 1);
      expect(progress, orderedEquals([...progress]..sort()));
      expect(p.tracker.status(ProcessingStage.export), StageStatus.skipped);
      await StagePipeline(p.path).runAll((_) {}, completed: (_) async => done, run: execute);
      expect(calls, [0, 1, 2, 3, 4]);
    });

    test('resume, rerun and invalidate only affected native checkpoints', () async {
      final p = StagePipeline('/not-a-real-project', isPanorama: true);
      var done = 2;
      final calls = <int>[];
      final resets = <int>[];
      Future<void> execute(String path, int stage, void Function(double) report) async {
        expect(stage, done);
        calls.add(stage);
        done++;
      }
      Future<void> reset(String path, int stage) async {
        resets.add(stage);
        done = stage;
      }
      await p.runStage(ProcessingStage.merging, (_) {},
          completed: (_) async => done, run: execute, reset: reset);
      expect(calls, [2]);
      await p.runAll((_) {}, completed: (_) async => done, run: execute, reset: reset);
      expect(calls, [2, 3, 4]);
      p.invalidateStage(ProcessingStage.toneMapping);
      await p.runAll((_) {}, completed: (_) async => done, run: execute, reset: reset);
      expect(resets, [4]);
      expect(calls, [2, 3, 4, 4]);
    });

    test('failed native step stops without falsely marking success', () async {
      final p = StagePipeline('/not-a-real-project');
      var done = 0;
      await expectLater(p.runAll((_) {}, completed: (_) async => done,
        run: (_, stage, _) async {
          if (stage == 2) throw StateError('merge failed');
          done++;
        }), throwsStateError);
      expect(done, 2);
      expect(p.tracker.status(ProcessingStage.merging), StageStatus.failed);
    });
  });

  group('StageTracker dependency tracking', () {
    test('new tracker has all stages as notRun', () {
      final t = StageTracker();
      for (final stage in ProcessingStage.values) {
        expect(t.status(stage), StageStatus.notRun);
      }
    });

    test('completing a stage marks downstream as still completable', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.status(ProcessingStage.importCapture), StageStatus.complete);
      // Downstream stages should still be notRun, not stale
      expect(t.status(ProcessingStage.metadataAnalysis), StageStatus.notRun);
    });

    test('invalidating a stage marks downstream stale', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      t.complete(ProcessingStage.imageGrouping, StageSettings());
      t.complete(ProcessingStage.rawPreparation, StageSettings());
      t.complete(ProcessingStage.alignment, StageSettings());

      // Invalidate imageGrouping - downstream rawPreparation and alignment should go stale
      t.invalidate(ProcessingStage.imageGrouping);
      expect(t.status(ProcessingStage.rawPreparation), StageStatus.stale);
      expect(t.status(ProcessingStage.alignment), StageStatus.stale);
      // importCapture should remain complete (upstream)
      expect(t.status(ProcessingStage.importCapture), StageStatus.complete);
    });

    test('canRun returns false when upstream not complete', () {
      final t = StageTracker();
      // metadataAnalysis depends on importCapture which is notRun
      expect(t.canRun(ProcessingStage.metadataAnalysis), isFalse);
      // importCapture has no upstream dependencies
      expect(t.canRun(ProcessingStage.importCapture), isTrue);
    });

    test('canRun returns true when upstream complete', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.canRun(ProcessingStage.metadataAnalysis), isTrue);
    });

    test('completedCount tracks completed stages', () {
      final t = StageTracker();
      expect(t.completedCount(), 0);
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.completedCount(), 1);
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      expect(t.completedCount(), 2);
    });

    test('progress returns fraction of completed stages', () {
      final t = StageTracker();
      expect(t.progress(), 0.0);
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.progress(), 1.0 / ProcessingStage.values.length);
    });

    test('staleStages returns only stale stages', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      t.invalidate(ProcessingStage.importCapture);
      // importCapture and metadataAnalysis should be stale (metadataAnalysis is downstream)
      final stale = t.staleStages();
      expect(stale.contains(ProcessingStage.importCapture), isTrue);
      expect(stale.contains(ProcessingStage.metadataAnalysis), isTrue);
    });

    test('upstream dependency chain is respected', () {
      final t = StageTracker();
      // alignment should not be runnable until importCapture is complete
      expect(t.canRun(ProcessingStage.alignment), isFalse);
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.canRun(ProcessingStage.alignment), isFalse); // metadataAnalysis still notRun
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      expect(t.canRun(ProcessingStage.alignment), isFalse); // imageGrouping still notRun
      t.complete(ProcessingStage.imageGrouping, StageSettings());
      expect(t.canRun(ProcessingStage.alignment), isFalse); // rawPreparation still notRun
      t.complete(ProcessingStage.rawPreparation, StageSettings());
      expect(t.canRun(ProcessingStage.alignment), isTrue);
    });

    test('invalidating upstream cascades to downstream', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      t.complete(ProcessingStage.imageGrouping, StageSettings());
      t.complete(ProcessingStage.rawPreparation, StageSettings());
      t.complete(ProcessingStage.alignment, StageSettings());
      t.complete(ProcessingStage.merging, StageSettings());
      t.complete(ProcessingStage.noiseReduction, StageSettings());
      t.complete(ProcessingStage.panoramaRegistration, StageSettings());
      t.complete(ProcessingStage.colorDevelopment, StageSettings());

      // Invalidate merging - downstream stages should go stale
      t.invalidate(ProcessingStage.merging);
      expect(t.status(ProcessingStage.noiseReduction), StageStatus.stale);
      expect(t.status(ProcessingStage.panoramaRegistration), StageStatus.stale);
      expect(t.status(ProcessingStage.colorDevelopment), StageStatus.stale);
      // Upstream stages remain complete
      expect(t.status(ProcessingStage.alignment), StageStatus.complete);
    });

    test('stageName returns human-readable names', () {
      expect(stageName(ProcessingStage.importCapture), 'Import / Capture');
      expect(stageName(ProcessingStage.merging), 'Merging');
      expect(stageName(ProcessingStage.export), 'Export');
    });

    test('stageDescription returns descriptions', () {
      final desc = stageDescription(ProcessingStage.merging);
      expect(desc, isNotEmpty);
      expect(desc, contains('HDR'));
    });

    test('StageSettings hash changes when values change', () {
      final s1 = StageSettings(values: {'a': 1});
      final s2 = StageSettings(values: {'a': 2});
      expect(s1.hash(), isNot(s2.hash()));
    });

    test('StageSettings hash is stable for same values', () {
      final s1 = StageSettings(values: {'a': 1, 'b': 2});
      final s2 = StageSettings(values: {'b': 2, 'a': 1});
      expect(s1.hash(), s2.hash());
    });

    test('updateSettings marks downstream stale when changed', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings(values: {'x': 1}));
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());

      // Change importCapture settings - metadataAnalysis should go stale
      t.updateSettings(ProcessingStage.importCapture, StageSettings(values: {'x': 2}));
      expect(t.status(ProcessingStage.metadataAnalysis), StageStatus.stale);
    });

    test('updateSettings does not mark stale when unchanged', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings(values: {'x': 1}));
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());

      t.updateSettings(ProcessingStage.importCapture, StageSettings(values: {'x': 1}));
      expect(t.status(ProcessingStage.metadataAnalysis), StageStatus.complete);
    });

    test('fail marks stage as failed', () {
      final t = StageTracker();
      t.fail(ProcessingStage.alignment, 'Alignment failed');
      expect(t.status(ProcessingStage.alignment), StageStatus.failed);
      expect(t.error(ProcessingStage.alignment), 'Alignment failed');
    });

    test('cancel marks stage as canceled', () {
      final t = StageTracker();
      t.cancel(ProcessingStage.merging);
      expect(t.status(ProcessingStage.merging), StageStatus.canceled);
    });

    test('skip marks stage and downstream as stale', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings());
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      t.complete(ProcessingStage.imageGrouping, StageSettings());
      t.skip(ProcessingStage.metadataAnalysis);
      expect(t.status(ProcessingStage.metadataAnalysis), StageStatus.skipped);
      expect(t.status(ProcessingStage.imageGrouping), StageStatus.stale);
    });

    test('reset clears stage state', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings(values: {'x': 1}));
      t.reset(ProcessingStage.importCapture);
      expect(t.status(ProcessingStage.importCapture), StageStatus.notRun);
      expect(t.error(ProcessingStage.importCapture), isNull);
    });

    test('isComplete returns true only for completed stages', () {
      final t = StageTracker();
      expect(t.isComplete(ProcessingStage.importCapture), isFalse);
      t.complete(ProcessingStage.importCapture, StageSettings());
      expect(t.isComplete(ProcessingStage.importCapture), isTrue);
    });

    test('toJson and fromJson round-trip', () {
      final t = StageTracker();
      t.complete(ProcessingStage.importCapture, StageSettings(values: {'x': 1}));
      t.complete(ProcessingStage.metadataAnalysis, StageSettings());
      final json = t.toJson();
      final t2 = StageTracker();
      t2.fromJson(json);
      expect(t2.status(ProcessingStage.importCapture), StageStatus.complete);
      expect(t2.status(ProcessingStage.metadataAnalysis), StageStatus.complete);
      expect(t2.status(ProcessingStage.imageGrouping), StageStatus.notRun);
      expect(t2.settings(ProcessingStage.importCapture).values, {'x': 1});
    });
  });

  group('stageApplicable', () {
    test('panorama stages only applicable for panoramas', () {
      expect(stageApplicable(ProcessingStage.panoramaRegistration, true, false), isTrue);
      expect(stageApplicable(ProcessingStage.panoramaRegistration, false, false), isFalse);
      expect(stageApplicable(ProcessingStage.seamOptimization, true, false), isTrue);
      expect(stageApplicable(ProcessingStage.seamOptimization, false, false), isFalse);
    });

    test('RAW preparation only applicable for RAW', () {
      expect(stageApplicable(ProcessingStage.rawPreparation, false, true), isTrue);
      expect(stageApplicable(ProcessingStage.rawPreparation, false, false), isFalse);
    });

    test('common stages always applicable', () {
      expect(stageApplicable(ProcessingStage.importCapture, false, false), isTrue);
      expect(stageApplicable(ProcessingStage.merging, false, false), isTrue);
      expect(stageApplicable(ProcessingStage.export, false, false), isTrue);
    });
  });

  group('specStageToNative', () {
    test('maps spec stages to native stages', () {
      expect(specStageToNative(ProcessingStage.importCapture), 0);
      expect(specStageToNative(ProcessingStage.alignment), 0);
      expect(specStageToNative(ProcessingStage.merging), 2);
      expect(specStageToNative(ProcessingStage.stitchingBlending), 3);
      expect(specStageToNative(ProcessingStage.toneMapping), 4);
      expect(specStageToNative(ProcessingStage.export), 4);
    });
  });
}
