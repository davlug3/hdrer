import 'dart:convert';
import 'dart:io';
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
    if (item is File) {
      // Only published alignment pixels/response data are shared. All later
      // stages map these read-only; a reset unlinks directory entries instead
      // of mutating the underlying file. Copy small metadata independently.
      const immutable = {'linear.f32', 'mask.u8', 'coverage.u8', 'bgr.u8', 'response.f32'};
      if (immutable.contains(item.uri.pathSegments.last)) {
        await Engine.cloneImmutable(item.path, target);
      } else {
        await item.copy(target);
      }
    }
  }
}

// Validate the native stage layout before seeding a new render. Only the
// reference proxy survives RAW registration. Non-reference proxies are scratch.
Future<bool> registrationReady(String dir, int count, {required bool raw}) async {
  try {
    if (await File('$dir/compacted').exists()) return false;
    final size = (await File('$dir/size.txt').readAsString()).trim()
        .split(RegExp(r'\s+')).map(int.parse).toList();
    final pixels = size[0] * size[1];
    if (pixels <= 0 || size[2] < 0 || size[2] >= count) return false;
    for (var i = 0; i < count; i++) {
      final frame = '$dir/$i';
      if (await File('$frame/mask.u8').length() != pixels) return false;
      if ((!raw || i == size[2]) &&
          await File('$frame/bgr.u8').length() != pixels * 3) {
        return false;
      }
      if (raw && (await File('$frame/linear.f32').length() != pixels * 12 ||
          await File('$frame/coverage.u8').length() != pixels)) {
        return false;
      }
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
    final geometry = edits?.trim().split('\n').skip(1).map((row) =>
        [double.parse(row.split(' ')[16]), ...row.split(' ').skip(28).take(6).map(double.parse)]).toList();
    final hasGeometry = geometry?.any((row) => row[0] != 0 || row[1] == 1 || row.last != 0) ?? false;
    String registrationFor(Object sources, int stack, List<MergeSettings> angles) => jsonEncode([5, sources, method, stack,
      if (hasGeometry) geometry,
      if (stack >= 0 || composite) angles.map((a) => a.registrationKey).toList(),
      if (stack < 0 && method < 3 && angles.any((a) => a.localStrength != 1))
        angles.every((a) => a.localStrength == angles.first.localStrength)
          ? angles.first.registrationKey : angles.map((a) => a.registrationKey).toList(),
      ]);
    final registration = registrationFor(sources, stack, bracketSettings);
    final key = jsonEncode([registration, projection, config.focalRatio,
      config.lensProfile, edits, 2, balance, level,
      if (bracketSettings.any((a) => a.radianceEv != 0)) bracketSettings.map((a) => a.radianceEv).toList(),
      if (useTuning) encodeBracketSettings(bracketSettings, settings.outputEv),
      if (stack >= 0) encodeStackSettings(settings),
      if (composite) encodeCompositeSettings(bracketSettings, settings.outputEv)]);
    final angles = <String, String>{};
    final angleKeys = [for (var i = 0; i < sources.length; i++) registrationFor([sources[i]], -1, [bracketSettings[i]])];
    Directory? seed;
    int seedDone = 0;
    await for (final entry in parent.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final marker = File('${entry.path}/cache.json');
      if (!await marker.exists()) continue;
      try {
        final data = jsonDecode(await marker.readAsString());
        if (data['registration'] != registration) {
          if (groups.length > 1 && method < 3 && edits == null) {
            final index = angleKeys.indexOf(data['registration'] as String);
            if (index >= 0 && await Engine.completed(entry.path) >= 2 &&
                !await File('${entry.path}/register/compacted').exists() &&
                await registrationReady('${entry.path}/register', groups[index].length, raw: method == 2)) {
              angles[angleKeys[index]] = entry.path;
            }
          }
          continue;
        }
        final done = await Engine.completed(entry.path);
        if (data['key'] == key && done < 5 && done > 0 &&
            !(done >= 3 && await File('${entry.path}/register/compacted').exists())) {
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
        if (done >= 1 && !await File('${entry.path}/register/compacted').exists()) {
          var valid = true;
          for (var i = 0; i < groups.length; i++) {
            final dir = '${entry.path}/register${groups.length > 1 ? '/angle-$i' : ''}';
            if (!await registrationReady(dir, groups[i].length, raw: method == 2 || method == 4 || method == 6)) {
              valid = false;
              break;
            }
          }
          if (valid && done > seedDone) { seed = entry; seedDone = done; }
        }
      } catch (_) {
        // A damaged cache entry must not prevent processing the originals.
      }
    }
    final path = await create(parent);
    try {
      if (seed != null) {
        for (final stage in ['register', if (seedDone >= 2) 'calibrate']) {
          await _copyStage('${seed.path}/$stage', '$path/$stage');
        }
      } else if (edits == null && angleKeys.every(angles.containsKey)) {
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
        shareInputs: true,
      );
      await File('$path/quality.v1').writeAsString('1 ${balance ? 1 : 0} ${level ? 1 : 0}\n', flush: true);
      if (stack < 0 && method < 3) {
        await File('$path/brackets.v2').writeAsString(encodeBracketSettings(bracketSettings, settings.outputEv), flush: true);
      }
      if (stack >= 0) await File('$path/stack.v1').writeAsString(encodeStackSettings(settings), flush: true);
      if (method == 5 || method == 6) {
        await File('$path/composites.v1').writeAsString(encodeCompositeSettings(bracketSettings, settings.outputEv), flush: true);
      }
      if (bracketSettings.any((a) => a.radianceEv != 0)) {
        await File('$path/angle-gains.v1').writeAsString('${bracketSettings.length}\n${bracketSettings.map((a) => a.radianceEv).join(' ')}\n', flush: true);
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

const _storageReserve = 32 * 1024 * 1024;

int estimateRenderBytes(List<int> pixels, List<int> counts, {
    required bool raw, required int completed, required int through}) {
  if (pixels.isEmpty || pixels.length != counts.length ||
      pixels.any((p) => p <= 0) || counts.any((n) => n <= 0)) {
    throw ArgumentError('Invalid render dimensions.');
  }
  if (completed > through) return 0;
  final total = pixels.fold<int>(0, (a, b) => a + b);
  int maxInt(int a, int b) => a > b ? a : b;
  final largest = pixels.reduce(maxInt);
  final grouped = pixels.length > 1;
  // Sum of angle areas is a planning estimate for the panorama canvas.
  // Exact dimensions are only known after alignment and geometry.
  final canvas = total;
  var registration = 0;
  for (var i = 0; i < pixels.length; i++) {
    registration += pixels[i] * (raw ? counts[i] * 14 + 3 : counts[i] * 4);
  }
  final radiance = canvas * 13 + (raw ? total : 0);
  var retained = 0;
  var peak = 0;
  for (var stage = completed; stage <= through; stage++) {
    switch (stage) {
      case 0:
        peak = maxInt(peak, retained + registration + largest * (raw ? 19 : 8));
        retained += registration;
        break;
      case 1:
        peak = maxInt(peak, retained + 4096);
        break;
      case 2:
        peak = maxInt(peak, retained + radiance + (grouped ? total * 14 : 0) + largest * 2);
        retained += radiance;
        break;
      case 3:
        retained += canvas * 8;
        peak = maxInt(peak, retained + canvas * 6);
        break;
      case 4:
        peak = maxInt(peak, retained + canvas * 14);
        break;
    }
  }
  return peak + _storageReserve;
}

/// Additional allocated space, not the total size of the existing workspace.
/// Returns null when dimensions cannot be determined, leaving native guards
/// responsible for precise filesystem and panorama allocation checks.
Future<int?> estimateProjectStorage(String path, int completed, int through) async {
  if (completed > through) return 0;
  final fields = (await File('$path/project.txt').readAsString()).trim().split(RegExp(r'\s+'));
  final count = int.parse(fields[1]), method = int.parse(fields[2]);
  final grouped = ['HDRER2', 'HDRER4', 'HDRER5'].contains(fields.first);
  // For master/preview work, geometry is already known. Use the actual canvas.
  if (completed >= 3) {
    final size = (await File('$path/${grouped ? 'merge' : 'register'}/size.txt').readAsString())
        .trim().split(RegExp(r'\s+'));
    final w = int.tryParse(size[0]), h = int.tryParse(size[1]);
    if (w != null && h != null && w > 0 && h > 0) {
      return estimateRenderBytes([w * h], [count],
          raw: [2, 4, 6].contains(method), completed: completed, through: through);
    }
  }
  final groupCount = grouped ? int.parse(fields[3 + count]) : 1;
  final counts = grouped
      ? fields.skip(4 + count).take(groupCount).map(int.parse).toList()
      : [count];
  final pixels = <int>[];
  var offset = 0;
  for (final n in counts) {
    final metadata = await Engine.sourceMetadata(path, offset);
    final dims = metadata['Dimensions']?.split(' × ').map(int.tryParse).toList();
    if (dims == null || dims.length != 2 || dims.any((d) => d == null || d <= 0)) return null;
    pixels.add(dims[0]! * dims[1]!);
    offset += n;
  }
  return estimateRenderBytes(pixels, counts,
      raw: [2, 4, 6].contains(method), completed: completed, through: through);
}

Future<String> finishRender(
  String path,
  void Function(double) progress, {
  Future<int> Function(String) completed = Engine.completed,
  Future<void> Function(String, int, void Function(double)) run = Engine.run,
  required StagePipeline pipeline,
  required bool hdr,
  bool direct = false,
}) async {
  // Use the 13-stage model with dependency tracking (SPEC §14).
  await pipeline.runAll(progress, completed: completed, run: run);
  final master = direct ? 'panorama.png' : hdr ? 'panorama.hdr' : 'stack.png';
  final preview = '$path/preview/preview.png';
  for (final file in [File('$path/master/$master'), File(preview)]) {
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('Missing render output: ${file.uri.pathSegments.last}');
    }
  }
  return preview;
}


