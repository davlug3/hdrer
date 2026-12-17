import 'lens_profile.dart';
import 'raw_formats.dart';

const int maxGroups = 16;
const int minPhotosPerGroup = 2;
const int maxPhotosPerGroup = 16;
const int maxTotalPhotos = 64;
const int maxUnorderedPhotos = 24;
const double minFocalRatio = 0.15;
const double maxFocalRatio = 10.0;

String? validatePickedGroup({
  required List<String> paths,
  required List<String> fileNames,
  required bool isRaw,
  required int existingGroupCount,
  required int existingTotalPhotos,
}) {
  if (paths.length != fileNames.length || paths.isEmpty) {
    return 'Some originals could not be read.';
  }
  if (isRaw && fileNames.any((name) => !supportedRawName(name))) {
    return 'Choose DNG, NEF, ARW, CR2, CR3 or RAF originals.';
  }
  if (paths.length < minPhotosPerGroup ||
      paths.length > maxPhotosPerGroup ||
      existingGroupCount >= maxGroups ||
      existingTotalPhotos + paths.length > maxTotalPhotos) {
    return 'Use 2–16 photos per angle, at most 64 total.';
  }
  return null;
}

String? validateUnorderedSelection({
  required List<List<String>> existingGroups,
  required int selectedCount,
  required int readableCount,
}) {
  if (existingGroups.isNotEmpty) {
    return 'Clear draft groups before analyzing unordered photos.';
  }
  if (readableCount != selectedCount ||
      selectedCount < minPhotosPerGroup ||
      selectedCount > maxUnorderedPhotos) {
    return 'Select 2–24 readable photos.';
  }
  return null;
}

class ValidatedProjectConfig {
  final double focalRatio;
  final List<double>? lensProfile;

  const ValidatedProjectConfig({
    required this.focalRatio,
    required this.lensProfile,
  });
}

ValidatedProjectConfig validateProjectCreation({
  required List<List<String>> groups,
  required int stack,
  required int projection,
  required bool calibrated,
  required String lensText,
  required String focalText,
  bool direct = false,
}) {
  final totalPhotos = groups.fold<int>(0, (sum, group) => sum + group.length);
  if (groups.isEmpty ||
      groups.length > maxGroups ||
      (direct
          ? stack >= 0 || groups.length < 2 || groups.any((g) => g.length != 1)
          : groups.any((g) => g.length < minPhotosPerGroup || g.length > maxPhotosPerGroup)) ||
      totalPhotos > maxTotalPhotos) {
    throw const FormatException('Check groups and focal ratio.');
  }
  if (stack >= 0 && groups.length != 1) {
    throw const FormatException('Check groups and focal ratio.');
  }
  if (stack < 0 && projection >= 0) {
    if (groups.length < 2) {
      throw const FormatException('Check groups and focal ratio.');
    }
    if (calibrated) {
      final profile = parseLensProfile(lensText);
      return ValidatedProjectConfig(focalRatio: 0.0, lensProfile: profile);
    }
    final trimmed = focalText.trim();
    if (trimmed.isEmpty) {
      return const ValidatedProjectConfig(focalRatio: 0.0, lensProfile: null);
    }
    final parsed = double.tryParse(trimmed);
    if (parsed == null ||
        !parsed.isFinite ||
        (parsed != 0.0 && (parsed < minFocalRatio || parsed > maxFocalRatio))) {
      throw const FormatException('Check groups and focal ratio.');
    }
    return ValidatedProjectConfig(focalRatio: parsed, lensProfile: null);
  }
  return const ValidatedProjectConfig(focalRatio: 0.0, lensProfile: null);
}

class RawMergeStats {
  final int missingUsableExposure;
  final int negativeChannelsClamped;

  const RawMergeStats({
    this.missingUsableExposure = 0,
    this.negativeChannelsClamped = 0,
  });

  bool get hasWarnings => missingUsableExposure > 0 || negativeChannelsClamped > 0;
}

RawMergeStats parseRawStatsLines(Iterable<String> lines) {
  var missing = 0;
  var negative = 0;
  for (final rawLine in lines) {
    final fields = rawLine.trim().split(RegExp(r'\s+'));
    if (fields.length < 2) continue;
    if (fields.first == 'no_usable_exposure') {
      missing += int.tryParse(fields.last) ?? 0;
    } else if (fields.first == 'negative_channels_clamped') {
      negative += int.tryParse(fields.last) ?? 0;
    }
  }
  return RawMergeStats(
    missingUsableExposure: missing,
    negativeChannelsClamped: negative,
  );
}

String buildStageCompletionMessage({
  required int completedStageIndex,
  required bool hasRawProfile,
  required RawMergeStats rawStats,
}) {
  var message = 'Stage complete.';
  if (completedStageIndex == 2 && hasRawProfile) {
    if (rawStats.missingUsableExposure > 0) {
      message +=
          ' ${rawStats.missingUsableExposure} angle pixels have no usable exposure and are masked. Try a shorter exposure.';
    }
    if (rawStats.negativeChannelsClamped > 0) {
      message +=
          ' ${rawStats.negativeChannelsClamped} negative color values were set to zero.';
    }
  }
  return message;
}
