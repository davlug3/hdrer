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
         stack: stack,
         projection: projection,
         calibrated: calibrated,
         lensText: lens,
         focalText: focal,
       ),
       edits = encodeEdits(groups, photos);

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
  final master = hdr ? 'panorama.hdr' : 'stack.png';
  final preview = '$path/preview/preview.png';
  for (final file in [File('$path/master/$master'), File(preview)]) {
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('Missing render output: ${file.uri.pathSegments.last}');
    }
  }
  return preview;
}
