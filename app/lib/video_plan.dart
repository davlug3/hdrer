import 'dart:io';

/// A native-advertised combination, never assembled from unrelated dropdowns.
class VideoProfile {
  const VideoProfile({required this.id, required this.camera, required this.label,
    required this.width, required this.height, required this.fps,
    required this.container, required this.codecs, required this.audio,
    required this.stabilization, this.bitrate});
  final String id, camera, label, container;
  final int width, height, fps;
  final List<String> codecs;
  final bool audio, stabilization;
  final int? bitrate;

  factory VideoProfile.fromMap(Map<Object?, Object?> data) {
    String str(String key) => data[key] as String;
    int number(String key) => (data[key] as num).toInt();
    final list = data['codecs'];
    final codecs = list is List
        ? list.map((c) => c as String).toList(growable: false)
        : data['codec'] is String ? [data['codec'] as String] : <String>[];
    final p = VideoProfile(id: str('id'), camera: str('camera'), label: str('label'),
      width: number('width'), height: number('height'), fps: number('fps'),
      container: str('container'), codecs: List.unmodifiable(codecs),
      audio: data['audio'] == true, stabilization: data['stabilization'] == true,
      bitrate: (data['bitrate'] as num?)?.toInt());
    if (p.id.isEmpty || p.width <= 0 || p.height <= 0 || p.fps <= 0 ||
        !['mp4', 'mov'].contains(p.container) ||
        p.codecs.any((c) => c.isEmpty) || p.codecs.toSet().length != p.codecs.length ||
        (p.bitrate != null && p.bitrate! <= 0)) {
      throw const FormatException('Invalid native video profile.');
    }
    return p;
  }

  void validate({required String codec, required bool useAudio, required bool stabilize}) {
    if (!codecs.contains(codec) || (useAudio && !audio) || (stabilize && !stabilization)) {
      throw ArgumentError('Requested recording combination is not advertised by the active session.');
    }
  }

  String outputName() => 'video.$container';

  bool matchesOpened(VideoProfile opened) =>
    opened.id == id && opened.camera == camera && opened.width == width &&
    opened.height == height && opened.fps == fps && opened.container == container &&
    (codecs.isEmpty || opened.codecs.every(codecs.contains));
}

String videoCodecLabel(String codec) => switch (codec) {
  'h264' || 'avc1' => 'H.264 / AVC',
  'hevc' || 'hvc1' || 'hev1' => 'H.265 / HEVC',
  'apcn' => 'ProRes 422',
  'apch' => 'ProRes 422 HQ',
  'apcs' => 'ProRes 422 LT',
  'apco' => 'ProRes 422 Proxy',
  _ => codec,
};

/// Native completion must point to the exact requested, nonempty app-owned file.
Future<File> verifyClipPath(String expected, String actual) async {
  final target = File(expected);
  final returned = File(actual);
  if (!await target.exists() || !await returned.exists() ||
      await target.resolveSymbolicLinks() != await returned.resolveSymbolicLinks() ||
      await target.length() == 0) {
    throw StateError('Recording did not return the requested nonempty original.');
  }
  final meta = File('${target.parent.path}/video.json');
  if (!await meta.exists() || await meta.length() == 0) {
    throw StateError('Recording metadata verification is missing.');
  }
  return target;
}
