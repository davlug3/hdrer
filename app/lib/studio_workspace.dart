import 'dart:convert';
import 'dart:io';
import 'studio_workflow_models.dart';

class StudioWorkspace {
  final Directory folder;
  StudioWorkspace(this.folder);

  String? relative(String? path) {
    if (path == null) return null;
    if (!path.startsWith('${folder.path}/')) throw StateError('Outside workspace');
    return path.substring(folder.path.length + 1);
  }

  String resolve(String path) {
    if (path.startsWith('/') || path.split('/').contains('..')) {
      throw const FormatException('Invalid project path.');
    }
    return '${folder.path}/$path';
  }

  Future<List<String>> copySources(List<String> paths) async {
    final batch = await folder.createTemp('sources-');
    final result = <String>[];
    try {
      for (final path in paths) {
        final dest = await Directory('${batch.path}/${result.length}').create();
        result.add((await File(path).copy('${dest.path}/${path.split('/').last}')).path);
      }
      return result;
    } catch (_) {
      await batch.delete(recursive: true);
      rethrow;
    }
  }

  Map<String, dynamic> photo(ImportedPhotoItem p) {
    final a = p.adjustments;
    return {'path': relative(p.path), 'angle': p.angleLabel,
      'exposure': p.exposureLabel, 'values': [a.exposureEv, a.contrast,
      a.highlights, a.shadows, a.warmth, a.saturation]};
  }

  ImportedPhotoItem decodePhoto(dynamic row) {
    final v = (row['values'] as List).cast<num>().map((x) => x.toDouble()).toList();
    return ImportedPhotoItem(path: resolve(row['path']), angleLabel: row['angle'],
      exposureLabel: row['exposure'], adjustments: PhotoAdjustments(
        exposureEv: v[0], contrast: v[1], highlights: v[2], shadows: v[3],
        warmth: v[4], saturation: v[5]));
  }

  Future<void> _pending = Future.value();
  Future<void> save(Map<String, dynamic> data) {
    final snapshot = jsonEncode({'version': 1, ...data});
    final write = _pending.then((_) async {
      final temp = await File(resolve('workspace.tmp')).writeAsString(snapshot, flush: true);
      await temp.rename(resolve('workspace.json'));
    });
    _pending = write.catchError((Object _) {});
    return write;
  }

  Future<Map<String,dynamic>> read() async {
    await _pending;
    final data = jsonDecode(await File(resolve('workspace.json')).readAsString());
    if (data['version'] != 1) throw const FormatException('Unknown workspace version');
    return data as Map<String,dynamic>;
  }
}

Future<String> diagnostics(String path) async {
  final lines = <String>[];
  for (final stage in ['register','merge','master']) {
    final dir = Directory('$path/$stage');
    if (!await dir.exists()) continue;
    await for (final file in dir.list(recursive:true,followLinks:false)) {
      if (file is! File) continue;
      final name = file.uri.pathSegments.last;
      if (name == 'geometry.txt') {
        final fields = (await file.readAsLines()).first.split(' ');
        final rotational = fields.first == 'HDRER_ROTATION';
        final percent = double.parse(fields.last) * 100;
        lines.add('Coverage ${percent.toStringAsFixed(1)}% · loop error ${fields[fields.length-2]}${rotational ? '' : ' px'}');
        if (!rotational) lines.add('${fields[3]} verified connections');
      } else if (name == 'alignment.txt' || name == 'bracket-local.txt' || name.startsWith('raw-stats') || name.startsWith('quality') || name.startsWith('motion-') || ['balance.txt','mesh.txt','level.txt','radial.txt','motion.txt','multiband.txt'].contains(name)) {
        final label = file.path.substring(path.length+1).replaceAll('.txt','');
        lines.add('$label · ${(await file.readAsString()).trim().replaceAll('_',' ')}');
      }
    }
  }
  return lines.join('\n');
}
