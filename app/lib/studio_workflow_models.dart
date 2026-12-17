import 'merge_settings.dart';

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
  String? projectPath;
  String? previousOutputPath;
  MergeSettings? settings;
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
  final lookup = {for (final p in photos) p.path: p.adjustments};
  final ordered = groups
      .expand((group) => group)
      .map((path) => lookup[path]!)
      .toList();
  if (!ordered.any((a) => a.isModified)) return null;
  final rows = ordered.map(
    (a) => [
      a.exposureEv,
      a.contrast,
      a.highlights,
      a.shadows,
      a.warmth,
      a.saturation,
    ].join(' '),
  );
  return '${ordered.length}\n${rows.join('\n')}\n';
}
