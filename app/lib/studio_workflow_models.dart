import 'merge_settings.dart';
import 'development_settings.dart';

class PhotoAdjustments {
  double exposureEv;
  double contrast;
  double highlights;
  double shadows;
  double whites;
  double blacks;
  double temperature;
  double tint;
  double vibrance;
  double saturation;
  double clarity;
  double dehaze;
  double sharpness;
  double texture;
  double luminanceNr;
  double chrominanceNr;
  double lensDistortion;
  double lensVignette;
  double warmth;
  // RGB curves: per-channel curve strength (simplified Bezier-like control)
  double rgbCurveR;
  double rgbCurveG;
  double rgbCurveB;
  // HSL adjustments (global)
  double hslHue;
  double hslSaturation;
  double hslLightness;
  // Levels: input black, gamma, input white
  double levelsBlack;
  double levelsGamma;
  double levelsWhite;
  // Crop: enabled + normalized rect
  bool cropEnabled;
  double cropX;
  double cropY;
  double cropWidth;
  double cropHeight;
  // Rotate: degrees
  double rotate;
  // Perspective keystone: X = right-edge convergence, Y = top-edge
  // convergence, each -0.45..0.45 (fraction of dimension, inset per side).
  double perspectiveX;
  double perspectiveY;

  PhotoAdjustments({
    this.exposureEv = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.temperature = 0.0,
    this.tint = 0.0,
    this.vibrance = 0.0,
    this.saturation = 0.0,
    this.clarity = 0.0,
    this.dehaze = 0.0,
    this.sharpness = 0.0,
    this.texture = 0.0,
    this.luminanceNr = 0.0,
    this.chrominanceNr = 0.0,
    this.lensDistortion = 0.0,
    this.lensVignette = 0.0,
    this.warmth = 0.0,
    this.rgbCurveR = 0.0,
    this.rgbCurveG = 0.0,
    this.rgbCurveB = 0.0,
    this.hslHue = 0.0,
    this.hslSaturation = 0.0,
    this.hslLightness = 0.0,
    this.levelsBlack = 0.0,
    this.levelsGamma = 1.0,
    this.levelsWhite = 1.0,
    this.cropEnabled = false,
    this.cropX = 0.0,
    this.cropY = 0.0,
    this.cropWidth = 1.0,
    this.cropHeight = 1.0,
    this.rotate = 0.0,
    this.perspectiveX = 0.0,
    this.perspectiveY = 0.0,
  });

  /// Shared native/workspace row format. Keep existing field order stable.
  List<double> get values => [
    exposureEv, contrast, highlights, shadows, whites, blacks,
    temperature, tint, vibrance, saturation, clarity, dehaze, sharpness,
    texture, luminanceNr, chrominanceNr, lensDistortion, lensVignette,
    warmth, rgbCurveR, rgbCurveG, rgbCurveB, hslHue, hslSaturation,
    hslLightness, levelsBlack, levelsGamma, levelsWhite,
    cropEnabled ? 1.0 : 0.0, cropX, cropY, cropWidth, cropHeight, rotate,
    perspectiveX, perspectiveY,
  ];

  factory PhotoAdjustments.fromValues(List<num> source) {
    var v = source.map((x) => x.toDouble()).toList();
    if (v.length == 6) {
      final old = v;
      v = List<double>.filled(19, 0);
      v.setRange(0, 4, old);
      v[18] = old[4];
      v[9] = old[5];
    }
    double get(int i, double fallback) => i < v.length ? v[i] : fallback;
    return PhotoAdjustments(
      exposureEv: get(0, 0), contrast: get(1, 0), highlights: get(2, 0),
      shadows: get(3, 0), whites: get(4, 0), blacks: get(5, 0),
      temperature: get(6, 0), tint: get(7, 0), vibrance: get(8, 0),
      saturation: get(9, 0), clarity: get(10, 0), dehaze: get(11, 0),
      sharpness: get(12, 0), texture: get(13, 0),
      luminanceNr: get(14, 0), chrominanceNr: get(15, 0),
      lensDistortion: get(16, 0), lensVignette: get(17, 0), warmth: get(18, 0),
      rgbCurveR: get(19, 0), rgbCurveG: get(20, 0), rgbCurveB: get(21, 0),
      hslHue: get(22, 0), hslSaturation: get(23, 0), hslLightness: get(24, 0),
      levelsBlack: get(25, 0), levelsGamma: get(26, 1),
      levelsWhite: get(27, 1), cropEnabled: get(28, 0) == 1,
      cropX: get(29, 0), cropY: get(30, 0), cropWidth: get(31, 1),
      cropHeight: get(32, 1), rotate: get(33, 0),
      perspectiveX: get(34, 0), perspectiveY: get(35, 0),
    );
  }

  PhotoAdjustments copy() => PhotoAdjustments.fromValues(values);

  bool get isModified =>
      exposureEv.abs() > 0.001 ||
      contrast.abs() > 0.001 ||
      highlights.abs() > 0.001 ||
      shadows.abs() > 0.001 ||
      whites.abs() > 0.001 ||
      blacks.abs() > 0.001 ||
      temperature.abs() > 0.001 ||
      tint.abs() > 0.001 ||
      vibrance.abs() > 0.001 ||
      saturation.abs() > 0.001 ||
      clarity.abs() > 0.001 ||
      dehaze.abs() > 0.001 ||
      sharpness.abs() > 0.001 ||
      texture.abs() > 0.001 ||
      luminanceNr.abs() > 0.001 ||
      chrominanceNr.abs() > 0.001 ||
      lensDistortion.abs() > 0.001 ||
      lensVignette.abs() > 0.001 ||
      warmth.abs() > 0.001 ||
      rgbCurveR.abs() > 0.001 ||
      rgbCurveG.abs() > 0.001 ||
      rgbCurveB.abs() > 0.001 ||
      hslHue.abs() > 0.001 ||
      hslSaturation.abs() > 0.001 ||
      hslLightness.abs() > 0.001 ||
      levelsBlack.abs() > 0.001 ||
      (levelsGamma - 1.0).abs() > 0.001 ||
      (levelsWhite - 1.0).abs() > 0.001 ||
      cropEnabled ||
      cropX.abs() > 0.001 ||
      cropY.abs() > 0.001 ||
      (cropWidth - 1.0).abs() > 0.001 ||
      (cropHeight - 1.0).abs() > 0.001 ||
      rotate.abs() > 0.001 ||
      perspectiveX.abs() > 0.001 ||
      perspectiveY.abs() > 0.001;

  void reset() {
    exposureEv = 0.0;
    contrast = 0.0;
    highlights = 0.0;
    shadows = 0.0;
    whites = 0.0;
    blacks = 0.0;
    temperature = 0.0;
    tint = 0.0;
    vibrance = 0.0;
    saturation = 0.0;
    clarity = 0.0;
    dehaze = 0.0;
    sharpness = 0.0;
    texture = 0.0;
    luminanceNr = 0.0;
    chrominanceNr = 0.0;
    lensDistortion = 0.0;
    lensVignette = 0.0;
    warmth = 0.0;
    rgbCurveR = 0.0;
    rgbCurveG = 0.0;
    rgbCurveB = 0.0;
    hslHue = 0.0;
    hslSaturation = 0.0;
    hslLightness = 0.0;
    levelsBlack = 0.0;
    levelsGamma = 1.0;
    levelsWhite = 1.0;
    cropEnabled = false;
    cropX = 0.0;
    cropY = 0.0;
    cropWidth = 1.0;
    cropHeight = 1.0;
    rotate = 0.0;
    perspectiveX = 0.0;
    perspectiveY = 0.0;
  }
}

String inputRow(PhotoAdjustments base, DevelopmentSettings edit) {
  final row = base.values.join(' ');
  final recipe = edit.nativeRecipe;
  return recipe == const DevelopmentSettings().nativeRecipe
      ? row : '$row | ${recipe.trim()}';
}

class ImportedPhotoItem {
  final String path;
  String angleLabel;
  String exposureLabel;
  final PhotoAdjustments adjustments;
  DevelopmentSettings rendition;
  final List<PhotoAdjustments> adjustmentHistory;

  ImportedPhotoItem({
    required this.path,
    required this.angleLabel,
    required this.exposureLabel,
    this.rendition = const DevelopmentSettings(),
    PhotoAdjustments? adjustments,
    List<PhotoAdjustments> adjustmentHistory = const [],
  }) : adjustments = adjustments ?? PhotoAdjustments(),
       adjustmentHistory = adjustmentHistory.map((a) => a.copy()).toList();

  ImportedPhotoItem copy() => ImportedPhotoItem(
    path: path, angleLabel: angleLabel, exposureLabel: exposureLabel,
    rendition: rendition, adjustments: adjustments.copy(), adjustmentHistory: adjustmentHistory,
  );

  ImportedPhotoItem withAdjustments(PhotoAdjustments next) {
    final history = [...adjustmentHistory, adjustments.copy()];
    return ImportedPhotoItem(path: path, angleLabel: angleLabel,
      exposureLabel: exposureLabel, rendition: rendition, adjustments: next.copy(),
      adjustmentHistory: history.skip(history.length > 20 ? history.length - 20 : 0).toList());
  }

  String get editRow => inputRow(adjustments, rendition);
  bool get edited => editRow != inputRow(PhotoAdjustments(), const DevelopmentSettings());

  String get fileName {
    final normalized = path.replaceAll('\\', '/');
    return normalized.split('/').last;
  }
}

class AngleMergeGroup {
  final String angleLabel;
  final List<String> photoPaths;
  bool merged;
  String? mergedOutputPath;
  String? projectPath;
  String? previousOutputPath;
  MergeSettings? settings;
  DevelopmentSettings? development;
  String note;

  AngleMergeGroup({
    required this.angleLabel,
    required this.photoPaths,
    this.merged = false,
    this.mergedOutputPath,
    this.note = 'Ready for merge',
  });
}

enum StitchSourceMode { mergedAngles, directPhotos, singlePhotos }

String inferExposureLabel(String fileName, int index) {
  final lower = fileName.toLowerCase();
  final match = RegExp(
    r'(?:^|[^0-9.])([+-]?\d+(?:\.\d+)?)\s*ev\b',
  ).firstMatch(lower);
  if (match != null) {
    final val = match.group(1)!;
    return val.startsWith('+') || val.startsWith('-') ? '$val EV' : '+$val EV';
  }
  return 'From metadata';
}

const unassigned = 'Unassigned';
const excluded = 'Excluded';

String inferAngleLabel(String fileName, int index, {int totalAngles = 1}) {
  final match = RegExp(
    r'(?:^|[^a-z0-9])(?:angle|pos|position)[ _-]?(\d+)(?!\d)',
    caseSensitive: false,
  ).firstMatch(fileName);
  final value = int.tryParse(match?.group(1) ?? '') ?? 0;
  return value >= 1 && value <= 16 ? 'Angle $value' : unassigned;
}

void autoOrganizePhotos(List<ImportedPhotoItem> items, {int angleCount = 1}) {
  for (final item in items) {
    if (item.angleLabel == unassigned || item.angleLabel.isEmpty) {
      item.angleLabel = inferAngleLabel(item.fileName, 0);
    }
    if (item.exposureLabel.isEmpty) {
      item.exposureLabel = inferExposureLabel(item.fileName, 0);
    }
  }
}

String nextAngle(Iterable<ImportedPhotoItem> photos) {
  final taken = photos.map((p) => p.angleLabel).toSet();
  for (var n = 1; n <= 16; n++) {
    if (!taken.contains('Angle $n')) return 'Angle $n';
  }
  throw StateError('A project supports up to 16 angles.');
}

// Native analysis supplies clusters of unique paths. Never map omitted
// duplicates onto the first angle or overwrite reviewed assignments.
void applyAnalysis(
  List<ImportedPhotoItem> items,
  List<List<String>> clusters, {
  required int ambiguous,
}) {
  final unique = clusters.expand((g) => g).toSet();
  for (final p in items) {
    if (!unique.contains(p.path)) p.angleLabel = excluded;
  }
  if (ambiguous != 0) return;
  for (final group in clusters) {
    final members = items
        .where((p) => group.contains(p.path) && p.angleLabel != excluded)
        .toList();
    if (members.length < 2 || members.length > 16) continue;
    final labels = members
        .map((p) => p.angleLabel)
        .where((label) => label != unassigned)
        .toSet();
    if (labels.length > 1 || !members.any((p) => p.angleLabel == unassigned)) {
      continue;
    }
    if (labels.isEmpty &&
        items
                .map((p) => p.angleLabel)
                .where((l) => l.startsWith('Angle '))
                .toSet()
                .length >=
            16) {
      continue;
    }
    final label = labels.isEmpty ? nextAngle(items) : labels.single;
    for (final p in members) {
      if (p.angleLabel == unassigned) p.angleLabel = label;
    }
  }
}

List<AngleMergeGroup> organizedGroups(List<ImportedPhotoItem> photos) {
  final map = <String, List<String>>{};
  final seen = <String>{};
  for (final photo in photos) {
    if (photo.angleLabel == excluded) continue;
    if (!RegExp(r'^Angle ([1-9]|1[0-6])$').hasMatch(photo.angleLabel)) {
      throw const FormatException('Assign or exclude each unassigned photo.');
    }
    if (!seen.add(photo.path)) {
      throw const FormatException('Remove duplicate photo paths.');
    }
    map.putIfAbsent(photo.angleLabel, () => []).add(photo.path);
  }
  if (map.isEmpty || seen.length > 64) {
    throw const FormatException('Select 2–64 photos.');
  }
  return map.entries.map((e) {
    if (e.value.length < 2 || e.value.length > 16) {
      throw FormatException('${e.key} needs 2–16 photos.');
    }
    return AngleMergeGroup(
      angleLabel: e.key,
      photoPaths: e.value,
      note: '${e.value.length} exposure(s) ready',
    );
  }).toList();
}

String? encodeEdits(List<List<String>> groups, List<ImportedPhotoItem> photos) {
  final lookup = {for (final p in photos) p.path: p};
  final ordered = groups
      .expand((group) => group)
      .map((path) => lookup[path]!)
      .toList();
  if (!ordered.any((a) => a.edited)) return null;
  final rows = ordered.map((a) => a.editRow);
  return '${ordered.length}\n${rows.join('\n')}\n';
}
