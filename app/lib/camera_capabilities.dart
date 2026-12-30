/// Versioned contract returned by the native Pro Camera bridge.
///
/// Version 1 deliberately describes the active still-capture session, not
/// every feature the device might support in another stream combination.
class CameraCapabilities {
  const CameraCapabilities({
    required this.schemaVersion,
    required this.platform,
    required this.captureFormat,
    required this.cameraName,
    required this.minIso,
    required this.maxIso,
    required this.minExposureNs,
    required this.maxExposureNs,
    required this.maxFrames,
    required this.maxZoom,
    required this.features,
    required this.session,
    this.lens,
  });

  final int schemaVersion;
  final String platform;
  final String captureFormat;
  final String cameraName;
  final int minIso;
  final int maxIso;
  final int minExposureNs;
  final int maxExposureNs;
  final int maxFrames;
  final double maxZoom;
  final Map<String, bool> features;
  final CameraSessionProfile session;
  final Map<Object?, Object?>? lens;

  bool supports(String feature) => features[feature] == true;

  factory CameraCapabilities.fromMap(
    Map<Object?, Object?> data, {Map<Object?, Object?>? lens}
  ) {
    int integer(String key) {
      final value = data[key];
      if (value is! num || !value.isFinite) {
        throw FormatException('Missing or invalid camera capability: $key');
      }
      return value.toInt();
    }

    double decimal(String key) {
      final value = data[key];
      if (value is! num || !value.isFinite) {
        throw FormatException('Missing or invalid camera capability: $key');
      }
      return value.toDouble();
    }

    final version = integer('schemaVersion');
    if (version != 1) {
      throw FormatException('Unsupported camera capability schema: $version');
    }
    final platform = data['platform'];
    final format = data['captureFormat'];
    final name = data['camera'];
    final rawSession = data['session'];
    if (platform is! String ||
        !const {'android', 'ios'}.contains(platform) ||
        !const {'dng', 'jpg'}.contains(format) ||
        name is! String ||
        rawSession is! Map) {
      throw const FormatException('Invalid camera capability identity or session.');
    }

    final minIso = integer('minIso');
    final maxIso = integer('maxIso');
    final minNs = integer('minNs');
    final maxNs = integer('maxNs');
    final maxFrames = integer('maxFrames');
    final maxZoom = decimal('maxZoom');
    if (minIso < 1 ||
        maxIso < minIso ||
        minNs < 1 ||
        maxNs < minNs ||
        maxFrames < 1 ||
        maxFrames > 7 ||
        maxZoom < 1) {
      throw const FormatException('Camera reported invalid capability limits.');
    }

    final features = <String, bool>{};
    for (final key in const [
      'rawBurst', 'focus', 'focusBracket', 'ois', 'autoExposure', 'zeroShutterLag', 'tapMetering',
      'awbLock', 'apertureControl', 'kelvin', 'torch',
    ]) {
      features[key] = data[key] == true;
    }

    return CameraCapabilities(
      schemaVersion: version,
      platform: platform,
      captureFormat: format as String,
      cameraName: name,
      minIso: minIso,
      maxIso: maxIso,
      minExposureNs: minNs,
      maxExposureNs: maxNs,
      maxFrames: maxFrames,
      maxZoom: maxZoom,
      features: Map.unmodifiable(features),
      session: CameraSessionProfile.fromMap(rawSession),
      lens: lens == null ? null : Map.unmodifiable(lens),
    );
  }
}

/// Output combination negotiated for the currently active capture session.
class CameraSessionProfile {
  const CameraSessionProfile({
    required this.kind,
    required this.previewWidth,
    required this.previewHeight,
    required this.captureWidth,
    required this.captureHeight,
    required this.maxFrames,
    this.analysisEnabled = false,
    this.analysisWidth = 0,
    this.analysisHeight = 0,
  });

  final String kind;
  final int previewWidth;
  final int previewHeight;
  final int captureWidth;
  final int captureHeight;
  final int maxFrames;
  final bool analysisEnabled;
  final int analysisWidth;
  final int analysisHeight;

  factory CameraSessionProfile.fromMap(Map raw) {
    int read(String key) {
      final value = raw[key];
      if (value is! num || !value.isFinite || value < 1) {
        throw FormatException('Invalid camera session field: $key');
      }
      return value.toInt();
    }

    final kind = raw['kind'];
    if (kind is! String || !const {'still-raw', 'still-jpeg'}.contains(kind)) {
      throw const FormatException('Invalid camera session kind.');
    }
    final rawAnalysis = raw['analysis'];
    var analysisEnabled = false;
    var analysisWidth = 0;
    var analysisHeight = 0;
    if (rawAnalysis != null) {
      if (rawAnalysis is! Map) {
        throw const FormatException('Invalid camera analysis stream profile.');
      }
      final enabled = rawAnalysis['enabled'];
      final width = rawAnalysis['width'];
      final height = rawAnalysis['height'];
      if (enabled is! bool || width is! num || height is! num ||
          !width.isFinite || !height.isFinite || width < 0 || height < 0 ||
          (enabled && (width < 1 || height < 1))) {
        throw const FormatException('Invalid camera analysis stream dimensions.');
      }
      analysisEnabled = enabled;
      analysisWidth = width.toInt();
      analysisHeight = height.toInt();
    }
    return CameraSessionProfile(
      kind: kind,
      previewWidth: read('previewWidth'),
      previewHeight: read('previewHeight'),
      captureWidth: read('captureWidth'),
      captureHeight: read('captureHeight'),
      maxFrames: read('maxFrames'),
      analysisEnabled: analysisEnabled,
      analysisWidth: analysisWidth,
      analysisHeight: analysisHeight,
    );
  }
}
