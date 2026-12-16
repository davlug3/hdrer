import 'dart:convert';
import 'dart:io';
import 'native/engine.dart';
import 'studio_validation.dart';
import 'studio_workflow_models.dart';

class RenderPlan {
  final List<List<String>> groups;
  final int method, projection, stack;
  final String? edits;
  final ValidatedProjectConfig config;

  RenderPlan(
    this.groups,
    List<ImportedPhotoItem> photos, {
    required this.method,
    this.stack = -1,
    this.projection = -1,
    bool calibrated = false,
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
       edits = encodeEdits(groups, photos);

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
    final registration = jsonEncode([1, sources, method, stack,
      if (method == 2 && stack >= 0) edits]);
    final key = jsonEncode([registration, projection, config.focalRatio,
      config.lensProfile, edits]);
    Directory? seed;
    await for (final entry in parent.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final marker = File('${entry.path}/cache.json');
      if (!await marker.exists()) continue;
      try {
        final data = jsonDecode(await marker.readAsString());
        if (data['registration'] != registration) continue;
        final done = await Engine.completed(entry.path);
        if (data['key'] == key) {
          final output = method >= 3 ? 'panorama.png' : stack >= 0 ? 'stack.png' : 'panorama.hdr';
          if ((done < 4 || await File('${entry.path}/master/$output').length() > 0) &&
              (done < 5 || await File('${entry.path}/preview/preview.png').length() > 0)) {
            return entry.path;
          }
        }
        if (done >= 2) seed = entry;
      } catch (_) {
        // A damaged cache entry must not prevent processing the originals.
      }
    }
    final path = await create(parent);
    try {
      if (seed != null) {
        for (final stage in ['register', 'calibrate']) {
          final from = Directory('${seed.path}/$stage');
          await Directory('$path/$stage').create();
          await for (final item in from.list(recursive: true, followLinks: false)) {
            final target = path + item.path.substring(seed.path.length);
            if (item is Directory) await Directory(target).create(recursive: true);
            if (item is File) await item.copy(target);
          }
        }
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
  required bool hdr,
  bool direct = false,
}) async {
  var done = await completed(path);
  if (done < 0 || done > 5) throw StateError('Invalid project stage.');
  while (done < 5) {
    if (await File('$path/.flutter-cancel').exists()) {
      throw StateError('Cancelled.');
    }
    final stage = done;
    await run(
      path,
      stage,
      (value) => progress((stage + value.clamp(0, 1)) / 5),
    );
    done = await completed(path);
    if (done != stage + 1) {
      throw StateError('Stage ${stage + 1} did not complete.');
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
