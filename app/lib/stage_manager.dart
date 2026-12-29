import 'dart:io';

import 'native/engine.dart';

/// A single processing stage in the 13-stage pipeline (SPEC §14).
///
/// Stages can be executed, rerun, skipped, canceled, or resumed individually.
/// Dependencies are tracked; changing upstream settings marks downstream stages
/// stale so only affected results are recomputed.
enum ProcessingStage {
  /// 1. Import or capture source media into the project workspace.
  importCapture,
  /// 2. Metadata analysis: EXIF/XMP/IPTC, exposure, camera/lens info.
  metadataAnalysis,
  /// 3. Image grouping: detect bracket sets, bursts, panorama angles.
  imageGrouping,
  /// 4. RAW preparation: demosaic, black/white level, bad-pixel correction.
  rawPreparation,
  /// 5. Alignment: register frames within each bracket/angle group.
  alignment,
  /// 6. Merging: HDR reconstruction, exposure fusion, stack merge.
  merging,
  /// 7. Noise reduction: luminance/chrominance NR, dehaze.
  noiseReduction,
  /// 8. Panorama registration: solve camera geometry across angles.
  panoramaRegistration,
  /// 9. Seam optimization: graph-cut seams, exposure/color matching.
  seamOptimization,
  /// 10. Stitching and blending: composite into panorama canvas.
  stitchingBlending,
  /// 11. Color development: exposure, WB, curves, HSL, local adjustments.
  colorDevelopment,
  /// 12. Tone mapping: scene-linear to display-referred conversion.
  toneMapping,
  /// 13. Export: write final output in the requested format.
  export,
}

/// Status of a processing stage.
enum StageStatus {
  notRun,      /// Stage has never been executed.
  queued,      /// Stage is waiting to run.
  running,     /// Stage is currently executing.
  complete,    /// Stage completed successfully.
  stale,       /// Upstream inputs/settings changed; needs recompute.
  skipped,     /// User explicitly skipped this stage.
  failed,      /// Stage execution failed.
  canceled,    /// Stage was canceled by the user.
}

/// Result of attempting to run a stage.
enum StageResult {
  success,     /// Stage completed.
  skipped,     /// Stage was skipped (not applicable or user skipped).
  failed,      /// Stage failed with an error.
  canceled,    /// Stage was canceled.
}

/// Dependency edge: stage -> list of stages that depend on it.
const Map<ProcessingStage, List<ProcessingStage>> stageDependencies = {
  ProcessingStage.importCapture: [
    ProcessingStage.metadataAnalysis,
  ],
  ProcessingStage.metadataAnalysis: [
    ProcessingStage.imageGrouping,
  ],
  ProcessingStage.imageGrouping: [
    ProcessingStage.rawPreparation,
    ProcessingStage.alignment,
  ],
  ProcessingStage.rawPreparation: [
    ProcessingStage.alignment,
  ],
  ProcessingStage.alignment: [
    ProcessingStage.merging,
  ],
  ProcessingStage.merging: [
    ProcessingStage.noiseReduction,
    ProcessingStage.panoramaRegistration,
    ProcessingStage.colorDevelopment,
  ],
  ProcessingStage.noiseReduction: [
    ProcessingStage.colorDevelopment,
  ],
  ProcessingStage.panoramaRegistration: [
    ProcessingStage.seamOptimization,
  ],
  ProcessingStage.seamOptimization: [
    ProcessingStage.stitchingBlending,
  ],
  ProcessingStage.stitchingBlending: [
    ProcessingStage.toneMapping,
  ],
  ProcessingStage.colorDevelopment: [
    ProcessingStage.toneMapping,
  ],
  ProcessingStage.toneMapping: [
    ProcessingStage.export,
  ],
  ProcessingStage.export: [],
};

/// Human-readable stage name.
String stageName(ProcessingStage stage) {
  switch (stage) {
    case ProcessingStage.importCapture: return 'Import / Capture';
    case ProcessingStage.metadataAnalysis: return 'Metadata Analysis';
    case ProcessingStage.imageGrouping: return 'Image Grouping';
    case ProcessingStage.rawPreparation: return 'RAW Preparation';
    case ProcessingStage.alignment: return 'Alignment';
    case ProcessingStage.merging: return 'Merging';
    case ProcessingStage.noiseReduction: return 'Noise Reduction';
    case ProcessingStage.panoramaRegistration: return 'Panorama Registration';
    case ProcessingStage.seamOptimization: return 'Seam Optimization';
    case ProcessingStage.stitchingBlending: return 'Stitching / Blending';
    case ProcessingStage.colorDevelopment: return 'Color Development';
    case ProcessingStage.toneMapping: return 'Tone Mapping';
    case ProcessingStage.export: return 'Export';
  }
}

/// One-line description of what the stage does.
String stageDescription(ProcessingStage stage) {
  switch (stage) {
    case ProcessingStage.importCapture:
      return 'Copy or capture source media into the project workspace.';
    case ProcessingStage.metadataAnalysis:
      return 'Read EXIF/XMP/IPTC, exposure, camera and lens information.';
    case ProcessingStage.imageGrouping:
      return 'Detect bracket sets, bursts, and panorama angle groups.';
    case ProcessingStage.rawPreparation:
      return 'Demosaic, black/white level, bad-pixel correction.';
    case ProcessingStage.alignment:
      return 'Register frames within each bracket/angle group.';
    case ProcessingStage.merging:
      return 'HDR reconstruction, exposure fusion, or stack merge.';
    case ProcessingStage.noiseReduction:
      return 'Luminance/chrominance noise reduction, dehaze.';
    case ProcessingStage.panoramaRegistration:
      return 'Solve camera geometry across panorama angles.';
    case ProcessingStage.seamOptimization:
      return 'Graph-cut seams, exposure and color matching.';
    case ProcessingStage.stitchingBlending:
      return 'Composite aligned frames into the output canvas.';
    case ProcessingStage.colorDevelopment:
      return 'Exposure, white balance, curves, HSL, local adjustments.';
    case ProcessingStage.toneMapping:
      return 'Convert scene-linear radiance to display-referred output.';
    case ProcessingStage.export:
      return 'Write final output in the requested format.';
  }
}

/// Settings hash for a stage, used to detect when upstream changes
/// should invalidate downstream results.
class StageSettings {
  /// Settings for this stage (JSON-serializable).
  final Map<String, dynamic> values;

  /// Hash of all upstream stage settings that affect this stage.
  final Map<ProcessingStage, String> upstreamHashes;

  StageSettings({this.values = const {}, this.upstreamHashes = const {}});

  String hash() {
    final all = <String>[];
    all.addAll(values.entries.map((e) => '${e.key}=${e.value}'));
    all.addAll(upstreamHashes.entries.map((e) => '${e.key.index}=${e.value}'));
    all.sort();
    return _hashString(all.join('|'));
  }

  @override
  String toString() => 'StageSettings(values=${values.length}, upstream=${upstreamHashes.length})';
}

/// Simple string hash for settings comparison (no external deps).
String _hashString(String input) {
  var hash = 0;
  for (var i = 0; i < input.length; i++) {
    hash = ((hash << 5) - hash) + input.codeUnitAt(i);
    hash = hash & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Tracks the state of all 13 processing stages for a project.
///
/// Provides dependency-aware invalidation: when a stage's settings change,
/// all downstream stages are marked stale. Only stale stages need recompute.
class StageTracker {
  final Map<ProcessingStage, StageStatus> _status = {};
  final Map<ProcessingStage, StageSettings> _settings = {};
  final Map<ProcessingStage, DateTime?> _lastRun = {};
  final Map<ProcessingStage, String> _error = {};

  StageTracker() {
    for (final stage in ProcessingStage.values) {
      _status[stage] = StageStatus.notRun;
    }
  }

  /// Current status of a stage.
  StageStatus status(ProcessingStage stage) => _status[stage]!;

  /// Whether a stage can be run (not running, and dependencies met).
  bool canRun(ProcessingStage stage) {
    final st = _status[stage]!;
    if (st == StageStatus.running) return false;
    // Check that all upstream stages are complete or not applicable.
    final deps = _upstreamStages(stage);
    for (final dep in deps) {
      final ds = _status[dep]!;
      if (ds != StageStatus.complete && ds != StageStatus.skipped) return false;
    }
    return true;
  }

  /// All upstream (transitive) stages that feed into [stage].
  List<ProcessingStage> _upstreamStages(ProcessingStage stage) {
    final result = <ProcessingStage>{};
    final queue = <ProcessingStage>[stage];
    while (queue.isNotEmpty) {
      final current = queue.removeLast();
      for (final entry in stageDependencies.entries) {
        if (entry.value.contains(current) && !result.contains(entry.key)) {
          result.add(entry.key);
          queue.add(entry.key);
        }
      }
    }
    return result.toList();
  }

  /// All downstream (transitive) stages affected by [stage].
  List<ProcessingStage> _downstreamStages(ProcessingStage stage) {
    final result = <ProcessingStage>{};
    final queue = <ProcessingStage>[stage];
    while (queue.isNotEmpty) {
      final current = queue.removeLast();
      for (final dep in stageDependencies[current] ?? const []) {
        if (!result.contains(dep)) {
          result.add(dep);
          queue.add(dep);
        }
      }
    }
    return result.toList();
  }

  void start(ProcessingStage stage) {
    _status[stage] = StageStatus.running;
    _error.remove(stage);
  }

  /// Mark [stage] as complete with the given settings.
  void complete(ProcessingStage stage, StageSettings settings) {
    _status[stage] = StageStatus.complete;
    _settings[stage] = settings;
    _lastRun[stage] = DateTime.now();
    _error.remove(stage);
  }

  /// Mark [stage] and all downstream stages as stale.
  void invalidate(ProcessingStage stage) {
    _status[stage] = StageStatus.stale;
    _error.remove(stage);
    for (final downstream in _downstreamStages(stage)) {
      if (_status[downstream]! == StageStatus.complete) {
        _status[downstream] = StageStatus.stale;
      }
    }
  }

  /// Mark [stage] as failed with [errorMessage].
  void fail(ProcessingStage stage, String errorMessage) {
    _status[stage] = StageStatus.failed;
    _error[stage] = errorMessage;
  }

  /// Mark [stage] as canceled.
  void cancel(ProcessingStage stage) {
    _status[stage] = StageStatus.canceled;
  }

  /// Mark [stage] as skipped by the user.
  void skip(ProcessingStage stage) {
    _status[stage] = StageStatus.skipped;
    for (final downstream in _downstreamStages(stage)) {
      if (_status[downstream]! == StageStatus.complete) {
        _status[downstream] = StageStatus.stale;
      }
    }
  }

  /// Mark [stage] as not yet run.
  void reset(ProcessingStage stage) {
    _status[stage] = StageStatus.notRun;
    _settings.remove(stage);
    _lastRun.remove(stage);
    _error.remove(stage);
  }

  /// Settings for a stage (or empty if none set).
  StageSettings settings(ProcessingStage stage) =>
      _settings[stage] ?? StageSettings();

  /// Update settings for [stage]; marks downstream stale if changed.
  void updateSettings(ProcessingStage stage, StageSettings settings) {
    final current = _settings[stage];
    if (current == null || current.hash() != settings.hash()) {
      _settings[stage] = settings;
      invalidate(stage);
    }
  }

  /// Error message for a failed stage, or null.
  String? error(ProcessingStage stage) => _error[stage];

  /// Whether [stage] has been successfully completed.
  bool isComplete(ProcessingStage stage) =>
      _status[stage]! == StageStatus.complete;

  /// Number of completed stages.
  int completedCount() =>
      _status.values.where((s) => s == StageStatus.complete).length;

  /// Total number of applicable stages (all 13).
  int totalCount() => ProcessingStage.values.length;

  /// Progress fraction (0.0 to 1.0) based on completed stages.
  double progress() => completedCount() / totalCount();

  /// List of stages that are stale and need recompute.
  List<ProcessingStage> staleStages() =>
      _status.entries
          .where((e) => e.value == StageStatus.stale)
          .map((e) => e.key)
          .toList();

  /// Serialize to JSON for persistence.
  Map<String, dynamic> toJson() {
    return {
      'status': _status.entries.map((e) => '${e.key.index}=${e.value.index}').join(','),
      'settings': {for (final e in _settings.entries) '${e.key.index}': {
        'values': e.value.values,
        'upstream': {for (final u in e.value.upstreamHashes.entries)
          '${u.key.index}': u.value},
      }},
      'lastRun': {for (final e in _lastRun.entries)
          '${e.key.index}': e.value?.millisecondsSinceEpoch},
      'errors': {for (final e in _error.entries) '${e.key.index}': e.value},
    };
  }

  /// Restore from JSON.
  void fromJson(Map<String, dynamic> data) {
    for (final s in ProcessingStage.values) {
      reset(s);
    }
    final statusStr = data['status'] as String?;
    if (statusStr != null) {
      for (final pair in statusStr.split(',')) {
        final parts = pair.split('=');
        if (parts.length == 2) {
          final idx = int.tryParse(parts[0]);
          final val = int.tryParse(parts[1]);
          if (idx != null && val != null && idx >= 0 && val >= 0 &&
              idx < ProcessingStage.values.length && val < StageStatus.values.length) {
            final status = StageStatus.values[val];
            _status[ProcessingStage.values[idx]] =
                status == StageStatus.running || status == StageStatus.queued
                    ? StageStatus.stale : status;
          }
        }
      }
    }
    ProcessingStage? stageFor(dynamic key) {
      final i = int.tryParse(key.toString());
      return i != null && i >= 0 && i < ProcessingStage.values.length
          ? ProcessingStage.values[i] : null;
    }
    final settings = data['settings'];
    if (settings is Map) {
      for (final entry in settings.entries) {
        final stage = stageFor(entry.key);
        final row = entry.value;
        if (stage == null || row is! Map || row['values'] is! Map) continue;
        final upstream = row['upstream'];
        _settings[stage] = StageSettings(
          values: Map<String, dynamic>.from(row['values'] as Map),
          upstreamHashes: {
            if (upstream is Map)
              for (final u in upstream.entries)
                if (stageFor(u.key) != null && u.value is String)
                  stageFor(u.key)!: u.value as String,
          },
        );
      }
    }
    final lastRun = data['lastRun'];
    if (lastRun is Map) {
      for (final entry in lastRun.entries) {
        final stage = stageFor(entry.key);
        if (stage != null && entry.value is int) {
          _lastRun[stage] = DateTime.fromMillisecondsSinceEpoch(entry.value as int);
        }
      }
    }
    final errors = data['errors'];
    if (errors is Map) {
      for (final entry in errors.entries) {
        final stage = stageFor(entry.key);
        if (stage != null && entry.value is String) {
          _error[stage] = entry.value as String;
        }
      }
    }
  }
}

/// Whether a spec stage is applicable to the current project type.
bool stageApplicable(ProcessingStage stage, bool isPanorama, bool isRaw) {
  switch (stage) {
    case ProcessingStage.panoramaRegistration:
    case ProcessingStage.seamOptimization:
    case ProcessingStage.stitchingBlending:
      return isPanorama;
    case ProcessingStage.rawPreparation:
      return isRaw;
    default:
      return true;
  }
}

/// Maps the 13 spec stages (SPEC §14) to the 5 native engine stages.
///
/// The native engine implements stages 0-4 (register, calibrate, merge,
/// master, preview). The spec's 13 stages are grouped so that each native
/// stage covers one or more spec stages. This mapping preserves backward
/// compatibility while exposing the full 13-stage model to the UI.
int specStageToNative(ProcessingStage stage) {
  switch (stage) {
    case ProcessingStage.importCapture: return 0;
    case ProcessingStage.metadataAnalysis: return 0;
    case ProcessingStage.imageGrouping: return 0;
    case ProcessingStage.rawPreparation: return 0;
    case ProcessingStage.alignment: return 0;
    case ProcessingStage.merging: return 2;
    case ProcessingStage.noiseReduction: return 2;
    case ProcessingStage.panoramaRegistration: return 2;
    case ProcessingStage.seamOptimization: return 2;
    case ProcessingStage.stitchingBlending: return 3;
    case ProcessingStage.colorDevelopment: return 2;
    case ProcessingStage.toneMapping: return 4;
    case ProcessingStage.export: return 4;
  }
}

/// Adapts the spec stages to the engine's five transactional checkpoints.
/// Shared native operations are atomic: they cannot honestly be run/skipped
/// separately. Import/grouping happen before project creation; export is an
/// explicit destination-based operation outside the render pipeline.
class StagePipeline {
  final String path;
  final StageTracker tracker = StageTracker();
  final bool isPanorama;
  final bool isRaw;
  bool _running = false;
  int? _resetFrom;

  StagePipeline(this.path, {this.isPanorama = false, this.isRaw = false}) {
    for (final stage in ProcessingStage.values) {
      if (!stageApplicable(stage, isPanorama, isRaw) ||
          stage == ProcessingStage.export) {
        tracker.skip(stage);
      }
    }
  }

  bool _applicable(ProcessingStage stage) =>
      stage != ProcessingStage.export &&
      stageApplicable(stage, isPanorama, isRaw);

  bool get _canceled => File('$path/.flutter-cancel').existsSync();

  void _reconcile(int done) {
    for (final stage in ProcessingStage.values) {
      if (!_applicable(stage)) continue;
      if (specStageToNative(stage) < done) {
        if (!tracker.isComplete(stage)) {
          tracker.complete(stage, tracker.settings(stage));
        }
      } else if (tracker.isComplete(stage)) {
        tracker.invalidate(stage);
      }
    }
  }

  Future<void> _executeThrough(
    int target,
    void Function(double) onProgress, {
    required Future<int> Function(String) completed,
    required Future<void> Function(String, int, void Function(double)) run,
    required Future<void> Function(String, int) reset,
  }) async {
    if (_running) throw StateError('Processing is already running.');
    _running = true;
    try {
      if (_canceled) throw StateError('Cancelled.');
      var done = await completed(path);
      if (done < 0 || done > 5) throw StateError('Invalid native checkpoint.');
      if (_resetFrom != null) {
        if (done > _resetFrom!) {
          await reset(path, _resetFrom!);
          done = await completed(path);
          if (done > _resetFrom!) throw StateError('Native reset failed.');
        }
        _resetFrom = null;
      }
      _reconcile(done);
      onProgress(done / 5);
      while (done <= target) {
        if (_canceled) throw StateError('Cancelled.');
        final stage = done;
        final covered = ProcessingStage.values.where(
          (s) => _applicable(s) && specStageToNative(s) == stage,
        ).toList();
        for (final s in covered) {
          tracker.start(s);
        }
        try {
          await run(path, stage, (p) {
            onProgress((stage + p.clamp(0.0, 1.0)) / 5);
          });
          done = await completed(path);
          if (done != stage + 1) {
            throw StateError('Native stage ${stage + 1} did not complete.');
          }
          _reconcile(done);
          onProgress(done / 5);
        } catch (error) {
          for (final s in covered) {
            if (_canceled) {
              tracker.cancel(s);
            } else {
              tracker.fail(s, error.toString());
            }
          }
          rethrow;
        }
      }
    } finally {
      _running = false;
    }
  }

  /// Execute the selected checkpoint and any missing prerequisites.
  Future<void> runStage(
    ProcessingStage stage,
    void Function(double) onProgress, {
    Future<int> Function(String) completed = Engine.completed,
    Future<void> Function(String, int, void Function(double)) run = Engine.run,
    Future<void> Function(String, int) reset = Engine.reset,
  }) async {
    if (!_applicable(stage)) {
      if (stage == ProcessingStage.export) {
        throw StateError('Export requires a destination.');
      }
      return;
    }
    await _executeThrough(specStageToNative(stage), onProgress,
        completed: completed, run: run, reset: reset);
  }

  /// Execute one native checkpoint (or missing prerequisites). Required
  /// calibration is a separate native checkpoint with no spec-stage alias.
  Future<void> runCheckpoint(
    int checkpoint, void Function(double) onProgress, {
    Future<int> Function(String) completed = Engine.completed,
    Future<void> Function(String, int, void Function(double)) run = Engine.run,
    Future<void> Function(String, int) reset = Engine.reset,
  }) {
    if (checkpoint < 0 || checkpoint >= 5) {
      throw RangeError.range(checkpoint, 0, 4);
    }
    return _executeThrough(checkpoint, onProgress,
        completed: completed, run: run, reset: reset);
  }

  void invalidateCheckpoint(int checkpoint) {
    if (checkpoint < 0 || checkpoint >= 5) {
      throw RangeError.range(checkpoint, 0, 4);
    }
    if (_running) throw StateError('Cannot invalidate a running pipeline.');
    if (_resetFrom == null || checkpoint < _resetFrom!) _resetFrom = checkpoint;
    for (final s in ProcessingStage.values) {
      if (_applicable(s) && specStageToNative(s) >= checkpoint) {
        tracker.invalidate(s);
      }
    }
  }

  /// Resume from actual disk checkpoints, including calibration and master.
  Future<void> runAll(
    void Function(double) onProgress, {
    Future<int> Function(String) completed = Engine.completed,
    Future<void> Function(String, int, void Function(double)) run = Engine.run,
    Future<void> Function(String, int) reset = Engine.reset,
  }) => _executeThrough(4, onProgress,
      completed: completed, run: run, reset: reset);

  /// Invalidate the entire native checkpoint and subsequent checkpoints.
  /// A plan with changed input/settings must be recreated by RenderPlan.
  void invalidateStage(ProcessingStage stage) {
    if (_running) throw StateError('Cannot invalidate a running pipeline.');
    if (!_applicable(stage)) return;
    invalidateCheckpoint(specStageToNative(stage));
  }

  StageSettings stageSettings(ProcessingStage stage) => tracker.settings(stage);
}
