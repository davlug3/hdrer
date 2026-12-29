import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/camera_capabilities.dart';

Map<Object?, Object?> sample({
  int version = 1,
  String platform = 'android',
  String format = 'dng',
  int maxFrames = 7,
}) => {
  'schemaVersion': version,
  'platform': platform,
  'captureFormat': format,
  'camera': 'Rear main',
  'minIso': 50,
  'maxIso': 6400,
  'minNs': 100000,
  'maxNs': 1000000000,
  'maxFrames': maxFrames,
  'maxZoom': 4.0,
  'rawBurst': true,
  'focus': true,
  'focusBracket': false,
  'ois': false,
  'autoExposure': true,
  'awbLock': true,
  'apertureControl': false,
  'kelvin': true,
  'torch': false,
  'session': {
    'kind': format == 'dng' ? 'still-raw' : 'still-jpeg',
    'previewWidth': 1280,
    'previewHeight': 720,
    'captureWidth': 4000,
    'captureHeight': 3000,
    'maxFrames': maxFrames,
  },
};

void main() {
  test('parses versioned native capabilities and active session profile', () {
    final capabilities = CameraCapabilities.fromMap(sample());
    expect(capabilities.schemaVersion, 1);
    expect(capabilities.platform, 'android');
    expect(capabilities.captureFormat, 'dng');
    expect(capabilities.supports('rawBurst'), isTrue);
    expect(capabilities.supports('ois'), isFalse);
    expect(capabilities.session.kind, 'still-raw');
    expect(capabilities.session.captureWidth, 4000);
    expect(capabilities.session.maxFrames, 7);
    expect(capabilities.lens, isNull);
  });

  test('retains metadata for the selected physical or logical lens', () {
    final lens = {
      'id': 'rear-tele',
      'label': 'Telephoto',
      'focalLengthsMm': [6.0],
      'apertures': [2.8],
      'pixelWidth': 4000,
      'pixelHeight': 3000,
    };
    final capabilities = CameraCapabilities.fromMap(sample(), lens: lens);
    expect(capabilities.lens?['id'], 'rear-tele');
    expect(capabilities.lens?['pixelWidth'], 4000);
  });

  test('parses optional negotiated analysis stream dimensions', () {
    final data = sample();
    (data['session'] as Map)['analysis'] = {
      'enabled': true,
      'width': 640,
      'height': 480,
    };
    final capabilities = CameraCapabilities.fromMap(data);
    expect(capabilities.session.analysisEnabled, isTrue);
    expect(capabilities.session.analysisWidth, 640);
    expect(capabilities.session.analysisHeight, 480);
  });

  test('rejects an enabled analysis stream without valid dimensions', () {
    final data = sample();
    (data['session'] as Map)['analysis'] = {
      'enabled': true,
      'width': 0,
      'height': 480,
    };
    expect(() => CameraCapabilities.fromMap(data), throwsFormatException);
  });

  test('accepts iOS JPEG session profile', () {
    final capabilities = CameraCapabilities.fromMap(
      sample(platform: 'ios', format: 'jpg', maxFrames: 3),
    );
    expect(capabilities.platform, 'ios');
    expect(capabilities.session.kind, 'still-jpeg');
    expect(capabilities.session.maxFrames, 3);
  });

  test('rejects unknown schema versions and malformed limits', () {
    expect(() => CameraCapabilities.fromMap(sample(version: 2)),
        throwsFormatException);
    expect(() => CameraCapabilities.fromMap(sample()..['maxFrames'] = 8),
        throwsFormatException);
    expect(() => CameraCapabilities.fromMap(sample()..['minIso'] = 0),
        throwsFormatException);
  });

  test('rejects missing or malformed active session data', () {
    final missing = sample()..remove('session');
    expect(() => CameraCapabilities.fromMap(missing), throwsFormatException);
    final malformed = sample()
      ..['session'] = {'kind': 'still-raw', 'previewWidth': 0};
    expect(() => CameraCapabilities.fromMap(malformed), throwsFormatException);
  });
}
