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
      a.highlights, a.shadows, a.whites, a.blacks, a.temperature, a.tint,
      a.vibrance, a.saturation, a.clarity, a.dehaze, a.sharpness, a.texture,
      a.luminanceNr, a.chrominanceNr, a.lensDistortion, a.lensVignette,
      a.warmth, a.rgbCurveR, a.rgbCurveG, a.rgbCurveB, a.hslHue,
      a.hslSaturation, a.hslLightness, a.levelsBlack, a.levelsGamma,
      a.levelsWhite, a.cropEnabled ? 1.0 : 0.0, a.cropX, a.cropY,
      a.cropWidth, a.cropHeight, a.rotate]};
  }

  ImportedPhotoItem decodePhoto(dynamic row) {
    final v = (row['values'] as List).cast<num>().map((x) => x.toDouble()).toList();
    double get(int i, double def) => i < v.length ? v[i].toDouble() : def;
    return ImportedPhotoItem(path: resolve(row['path']), angleLabel: row['angle'],
      exposureLabel: row['exposure'], adjustments: PhotoAdjustments(
        exposureEv: get(0, 0), contrast: get(1, 0), highlights: get(2, 0),
        shadows: get(3, 0), whites: get(4, 0), blacks: get(5, 0),
        temperature: get(6, 0), tint: get(7, 0), vibrance: get(8, 0),
        saturation: get(9, 0), clarity: get(10, 0), dehaze: get(11, 0),
        sharpness: get(12, 0), texture: get(13, 0),
        luminanceNr: get(14, 0), chrominanceNr: get(15, 0),
        lensDistortion: get(16, 0), lensVignette: get(17, 0), warmth: get(18, 0),
        rgbCurveR: get(19, 0), rgbCurveG: get(20, 0), rgbCurveB: get(21, 0),
        hslHue: get(22, 0), hslSaturation: get(23, 0), hslLightness: get(24, 0),
        levelsBlack: get(25, 0), levelsGamma: get(26, 1.0),
        levelsWhite: get(27, 1.0),
        cropEnabled: get(28, 0) == 1.0,
        cropX: get(29, 0), cropY: get(30, 0), cropWidth: get(31, 1.0),
        cropHeight: get(32, 1.0), rotate: get(33, 0)));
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
