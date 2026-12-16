class PhotoAdjustments {
  double exposureEv;
  double contrast;
  double highlights;
  double shadows;
  double warmth;
  double saturation;

  PhotoAdjustments({
    this.exposureEv = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.warmth = 0.0,
    this.saturation = 0.0,
  });

  PhotoAdjustments copy() => PhotoAdjustments(
        exposureEv: exposureEv,
        contrast: contrast,
        highlights: highlights,
        shadows: shadows,
        warmth: warmth,
        saturation: saturation,
      );

  bool get isModified =>
      exposureEv.abs() > 0.001 ||
      contrast.abs() > 0.001 ||
      highlights.abs() > 0.001 ||
      shadows.abs() > 0.001 ||
      warmth.abs() > 0.001 ||
      saturation.abs() > 0.001;

  void reset() {
    exposureEv = 0.0;
    contrast = 0.0;
    highlights = 0.0;
    shadows = 0.0;
    warmth = 0.0;
    saturation = 0.0;
  }
}

class ImportedPhotoItem {
  final String path;
  String angleLabel;
  String exposureLabel;
  final PhotoAdjustments adjustments;

  ImportedPhotoItem({
    required this.path,
    required this.angleLabel,
    required this.exposureLabel,
    PhotoAdjustments? adjustments,
  }) : adjustments = adjustments ?? PhotoAdjustments();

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
  String note;

  AngleMergeGroup({
    required this.angleLabel,
    required this.photoPaths,
    this.merged = false,
    this.mergedOutputPath,
    this.note = 'Ready for merge',
  });
}

enum StitchSourceMode {
  mergedAngles,
  directPhotos,
}

String inferExposureLabel(String fileName, int index) {
  final lower = fileName.toLowerCase();
  final match = RegExp(r'([+-]?\d+(?:\.\d+)?)\s*ev').firstMatch(lower);
  if (match != null) {
    final val = match.group(1)!;
    return val.startsWith('+') || val.startsWith('-') ? '$val EV' : '+$val EV';
  }
  if (lower.contains('under') || lower.contains('dark') || lower.contains('exp1')) {
    return '-1.0 EV';
  }
  if (lower.contains('over') || lower.contains('bright') || lower.contains('exp3')) {
    return '+1.0 EV';
  }
  final offsets = ['-1.0 EV', '0.0 EV', '+1.0 EV', '-2.0 EV', '+2.0 EV'];
  return offsets[index % offsets.length];
}

String inferAngleLabel(String fileName, int index, {int totalAngles = 3}) {
  final lower = fileName.toLowerCase();
  final angleMatch = RegExp(r'(?:angle|pos|shot|cam)[_-]?(\d+)').firstMatch(lower);
  if (angleMatch != null) {
    return 'Angle ${int.parse(angleMatch.group(1)!)}';
  }
  final bucket = (index % totalAngles.clamp(1, 8)) + 1;
  return 'Angle $bucket';
}

void autoOrganizePhotos(List<ImportedPhotoItem> items, {int angleCount = 2}) {
  final effectiveAngles = angleCount.clamp(1, 8);
  for (var i = 0; i < items.length; i++) {
    items[i].angleLabel = inferAngleLabel(items[i].fileName, i, totalAngles: effectiveAngles);
    items[i].exposureLabel = inferExposureLabel(items[i].fileName, i);
  }
}
