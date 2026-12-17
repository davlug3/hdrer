import 'dart:convert';
import 'dart:io';
import 'diagnostic_log.dart';
import 'merge_settings.dart';
import 'native/engine.dart';
import 'stage_manager.dart';
import 'studio_validation.dart';
import 'studio_workflow_models.dart';

Future<void> _copyStage(String from, String to, {bool skipDone = false}) async {
  await Directory(to).create(recursive: true);
  await for (final item in Directory(from).list(recursive: true, followLinks: false)) {
    if (skipDone && item.path == '$from/done') continue;
    final target = to + item.path.substring(from.length);
    if (item is Directory) await Directory(target).create(recursive: true);
    if (item is File) await item.copy(target);
  }
}

// Validate the native stage layout before seeding a new render. Only the
// reference proxy survives RAW registration. Non-reference proxies are scratch.
Future<bool> registrationReady(String dir, int count, {required bool raw}) async {
  try {
    final size = (await File('$dir/size.txt').readAsString()).trim()
        .split(RegExp(r'\s+')).map(int.parse).toList();
    final pixels = size[0] * size[1];
    if (pixels <= 0 || size[2] < 0 || size[2] >= count) return false;
    for (var i = 0; i < count; i++) {
      final frame = '$dir/$i';
      if (await File('$frame/mask.u8').length() != pixels) return false;
      if ((!raw || i == size[2]) &&
          await File('$frame/bgr.u8').length() != pixels * 3) return false;
      if (raw && (await File('$frame/linear.f32').length() != pixels * 12 ||
          await File('$frame/coverage.u8').length() != pixels)) return false;
    }
    return true;
  } catch (_) {
    return false;
  }
}

class RenderPlan {
  final List<List<String>> groups;
  final int method, projection, stack;
  final String? edits;
  final bool balance, level;
  final MergeSettings settings;
  final List<MergeSettings>? angleSettings;
  List<MergeSettings> get bracketSettings => angleSettings ?? List.filled(groups.length, settings);
  final ValidatedProjectConfig config;

  RenderPlan(
    this.groups,
    List<ImportedPhotoItem> photos, {
    required this.method,
    this.stack = -1,
    this.projection = -1,
    bool calibrated = false,
    this.balance = false,
    this.level = false,
    this.settings = const MergeSettings(),
    this.angleSettings,
    String lens = '',
    String focal = '',
  }) : config = validateProjectCreation(
         groups: groups,
         direct: method == 3 || method == 4,
         stack: stack,
         projection: projection,
         calibrated: calibrated,
         lensText: lens,
         focalText: focal,
       ),
       edits = encodeEdits(groups, photos) {
    if ((method == 5 || method == 6) && (groups.length < 2 || bracketSettings.any((a) => a.algorithm.isHdr))) {
      throw ArgumentError('Composite panoramas require non-HDR merge settings for every angle.');
    }
    if (angleSettings != null && angleSettings!.length != groups.length) {
      throw ArgumentError('One settings row per angle is required.');
    }
  }

  // Source paths point at immutable, uniquely named workspace copies.
  Future<String> cached(Directory parent) async {
    final sources = <Object>[];
    for (final group in groups) {
      final files = <Object>[];
      for (final path in group) {
        final stat = await File(path).stat();
        if (stat.type != FileSystemEntityType.file) {
          throw StateError('Missing original: ${path.split('/').last}');
        }
        files.add([path.substring(parent.path.length), stat.size,
          stat.modified.microsecondsSinceEpoch]);
      }
      sources.add(files);
    }
    final useTuning = stack < 0 && method < 3;
    final composite = method == 5 || method == 6;
    String registrationFor(Object sources, int stack, List<MergeSettings> angles) => jsonEncode([stack >= 0 || composite ? 3 : 2, sources, method, stack,
      if (stack >= 0 || composite) angles.map((a) => a.registrationKey).toList(),
      if (stack < 0 && method < 3 && angles.any((a) => a.localStrength != 1))
        angles.every((a) => a.localStrength == angles.first.localStrength)
          ? angles.first.registrationKey : angles.map((a) => a.registrationKey).toList(),
      if ((method == 2 && stack >= 0) || method == 6) edits]);
    final registration = registrationFor(sources, stack, bracketSettings);
    final key = jsonEncode([registration, projection, config.focalRatio,
      config.lensProfile, edits, 2, balance, level,
      if (useTuning) encodeBracketSettings(bracketSettings, settings.outputEv),
      if (stack >= 0) encodeStackSettings(settings),
      if (composite) encodeCompositeSettings(bracketSettings, settings.outputEv)]);
    final angles = <String, String>{};
    final angleKeys = [for (var i = 0; i < sources.length; i++) registrationFor([sources[i]], -1, [bracketSettings[i]])];
    Directory? seed;
    await for (final entry in parent.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final marker = File('${entry.path}/cache.json');
      if (!await marker.exists()) continue;
      try {
        final data = jsonDecode(await marker.readAsString());
        if (data['registration'] != registration) {
          if (groups.length > 1 && method < 3) {
            final index = angleKeys.indexOf(data['registration'] as String);
            if (index >= 0 && await Engine.completed(entry.path) >= 2 &&
                await registrationReady('${entry.path}/register', groups[index].length, raw: method == 2)) {
              angles[angleKeys[index]] = entry.path;
            }
          }
          continue;
        }
        final done = await Engine.completed(entry.path);
        if (data['key'] == key && done < 5 && done > 0) {
          for (var i = 0; i < groups.length; i++) {
            final dir = '${entry.path}/register${groups.length > 1 ? '/angle-$i' : ''}';
            if (!await registrationReady(dir, groups[i].length, raw: method == 2 || method == 4 || method == 6)) {
              throw const FormatException('Incomplete registration');
            }
          }
        }
        if (data['key'] == key) {
          final output = method >= 3 ? 'panorama.png' : stack >= 0 ? 'stack.png' : 'panorama.hdr';
          if ((done < 4 || await File('${entry.path}/master/$output').length() > 0) &&
              (done < 5 || await File('${entry.path}/preview/preview.png').length() > 0)) {
            return entry.path;
          }
        }
        if (done >= 2) {
          var valid = true;
          for (var i = 0; i < groups.length; i++) {
            final dir = '${entry.path}/register${groups.length > 1 ? '/angle-$i' : ''}';
            if (!await registrationReady(dir, groups[i].length, raw: method == 2 || method == 4 || method == 6)) {
              valid = false;
              break;
            }
          }
          if (valid) seed = entry;
        }
      } catch (_) {
        // A damaged cache entry must not prevent processing the originals.
      }
    }
    final path = await create(parent);
    try {
      if (seed != null) {
        for (final stage in ['register', 'calibrate']) {
          await _copyStage('${seed.path}/$stage', '$path/$stage');
        }
      } else if (angleKeys.every(angles.containsKey)) {
        // Group registration is independent per view. Reuse only the first
        // response since the native grouped pipeline calibrates from view 0.
        for (var i = 0; i < groups.length; i++) {
          await _copyStage('${angles[angleKeys[i]]!}/register',
              '$path/register/angle-$i', skipDone: true);
        }
        await _copyStage('${angles[angleKeys.first]!}/calibrate', '$path/calibrate');
        await File('$path/register/done').writeAsString('HDRER1', flush: true);
      }
      await File('$path/cache.json').writeAsString(
        jsonEncode({'registration': registration, 'key': key}), flush: true);
      return path;
    } catch (_) {
      await Directory(path).delete(recursive: true);
      rethrow;
    }
  }

  // Create the frozen inputs and their matching edit order together. A failed
  // edit write must not leave a visible project that silently ignores edits.
  Future<String> create(Directory parent) async {
    final temp = await parent.createTemp('.creating-');
    final name = 'project-${DateTime.now().microsecondsSinceEpoch}';
    final path = '${temp.path}/$name';
    try {
      await Engine.create(
        path,
        groups,
        method,
        projection,
        config.focalRatio,
        stack,
        profile: config.lensProfile,
      );
      await File('$path/quality.v1').writeAsString('1 ${balance ? 1 : 0} ${level ? 1 : 0}\n', flush: true);
      if (stack < 0 && method < 3) {
        await File('$path/brackets.v2').writeAsString(encodeBracketSettings(bracketSettings, settings.outputEv), flush: true);
      }
      if (stack >= 0) await File('$path/stack.v1').writeAsString(encodeStackSettings(settings), flush: true);
      if (method == 5 || method == 6) {
        await File('$path/composites.v1').writeAsString(encodeCompositeSettings(bracketSettings, settings.outputEv), flush: true);
      }
      if (edits != null) {
        await File('$path/edits.v1').writeAsString(edits!, flush: true);
      }
      return (await Directory(path).rename('${parent.path}/$name')).path;
    } finally {
      await temp.delete(recursive: true);
    }
  }
}

Future<String> finishRender(
  String path,
  void Function(double) progress, {
  Future<int> Function(String) completed = Engine.completed,
  Future<void> Function(String, int, void Function(double)) run = Engine.run,
  StagePipeline? pipeline,
  required bool hdr,
  bool direct = false,
}) async {
  // If a StagePipeline is provided, use the 13-stage model with dependency tracking.
  if (pipeline != null) {
    await pipeline.runAll(progress, completed: completed, run: run);
  } else {
    // Legacy 5-stage native engine path.
    var done = await completed(path);
    if (done < 0 || done > 5) throw StateError('Invalid project stage.');
    while (done < 5) {
      if (await File('$path/.flutter-cancel').exists()) {
        throw StateError('Cancelled.');
      }
      final stage = done;
      final clock = Stopwatch()..start();
      DiagnosticLog.event('render', 'Stage ${stage + 1}/5 started (hdr=$hdr direct=$direct)');
      try {
        await run(
          path,
          stage,
          (value) => progress((stage + value.clamp(0, 1)) / 5),
        );
        done = await completed(path);
        if (done != stage + 1) {
          throw StateError('Stage ${stage + 1} did not complete.');
        }
        DiagnosticLog.event('render', 'Stage ${stage + 1}/5 completed in ${clock.elapsedMilliseconds} ms');
      } catch (error) {
        DiagnosticLog.event('render', 'Stage ${stage + 1}/5 failed after ${clock.elapsedMilliseconds} ms: $error');
        rethrow;
      } finally {
        DiagnosticLog.resources();
      }
    }
  }
  final master = direct ? 'panorama.png' : hdr ? 'panorama.hdr' : 'stack.png';
  final preview = '$path/preview/preview.png';
  for (final file in [File('$path/master/$master'), File(preview)]) {
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('Missing render output: ${file.uri.pathSegments.last}');
    }
  }
  return preview;
}

