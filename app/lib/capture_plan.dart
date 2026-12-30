import 'dart:math' as math;

/// RAW bracketing does not depend on OIS. Fixed WB is an alternative to AWB lock.
String? rawBurstCapabilityIssue(Map<Object?, Object?> capabilities, int awbMode) {
  if (capabilities['rawBurst'] != true) {
    return 'This camera lacks manual RAW bracketing. Choose another camera or Single photo.';
  }
  if (awbMode == 1 && capabilities['awbLock'] != true) {
    return 'AWB lock unavailable. Choose a fixed preset in WB & Color.';
  }
  return null;
}

class SensorLimits {
  final int minIso, maxIso, minNs, maxNs, maxFrames;
  final bool focus;
  const SensorLimits(this.minIso, this.maxIso, this.minNs, this.maxNs,
      this.maxFrames, this.focus);

  factory SensorLimits.fromMap(Map<Object?, Object?> data) {
    int read(String key) => (data[key] as num).toInt();
    final limits = SensorLimits(read('minIso'), read('maxIso'), read('minNs'),
        read('maxNs'), read('maxFrames'), data['focus'] == true);
    if (limits.minIso < 1 || limits.maxIso < limits.minIso ||
        limits.minNs < 1 || limits.maxNs <= limits.minNs || limits.maxFrames < 1) {
      throw StateError('This camera cannot capture manual RAW sequences.');
    }
    return limits;
  }

  /// Match Camera2 compensation quantization (ties toward positive infinity).
  /// Use manual shutter bracketing when compensation is unavailable.
  List<int> rawBurstTimes(int iso, int baseNs, List<double> offsets,
      {required int evMin, required int evMax, required double evStep}) {
    if (iso < minIso || iso > maxIso || baseNs < minNs || baseNs > maxNs ||
        offsets.length < 2 || offsets.length > maxFrames || offsets.length > 7 ||
        offsets.any((ev) => !ev.isFinite || ev.abs() > 16)) {
      throw ArgumentError('Invalid RAW burst.');
    }
    final times = offsets.map((ev) {
      final applied = evMax > evMin && evStep.isFinite && evStep > 0
          ? (ev / evStep + .5).floor().clamp(evMin, evMax) * evStep
          : ev;
      return (baseNs * math.pow(2, applied)).round().clamp(minNs, maxNs).toInt();
    }).toList();
    if (times.toSet().length != times.length) {
      throw ArgumentError('Two EV offsets resolve to the same exposure.');
    }
    return times;
  }

  /// Custom offsets may be uneven and unordered. Never silently clamp.
  List<int> customExposures(int iso, int baseNs, List<double> offsets) {
    if (iso < minIso || iso > maxIso || offsets.isEmpty ||
        offsets.length > maxFrames || offsets.length > 16 ||
        offsets.any((v) => !v.isFinite || v.abs() > 16)) {
      throw ArgumentError('Invalid custom exposure sequence.');
    }
    final times = offsets.map((v) => (baseNs * math.pow(2, v)).round()).toList();
    if (times.any((v) => v < minNs || v > maxNs) ||
        times.toSet().length != times.length) {
      throw ArgumentError('Custom exposures exceed sensor range or duplicate a shutter time.');
    }
    return times;
  }

  List<int> isoSequence(List<int> gains, int baseNs) {
    if (gains.isEmpty || gains.length > maxFrames || gains.length > 16 ||
        baseNs < minNs || baseNs > maxNs ||
        gains.any((v) => v < minIso || v > maxIso) ||
        gains.toSet().length != gains.length) {
      throw ArgumentError('Invalid ISO bracket.');
    }
    return List.filled(gains.length, baseNs);
  }

  /// Normalized lens positions: 0 near, 1 far. Not physical distance.
  List<double> focusSequence(List<double> positions) {
    if (!focus || positions.length < 2 || positions.length > maxFrames ||
        positions.length > 7 ||
        positions.any((v) => !v.isFinite || v < 0 || v > 1)) {
      throw ArgumentError('Invalid focus bracket.');
    }
    final sorted = [...positions]..sort();
    for (var i = 1; i < sorted.length; i++) {
      if (sorted[i] - sorted[i-1] < 0.01) {
        throw ArgumentError('Focus positions must differ by at least 1%.');
      }
    }
    return List.unmodifiable(positions);
  }

  List<int> exposures({required int iso, required int baseNs,
      required int count, required int stops, required bool stack}) {
    if (iso < minIso || iso > maxIso || count < 2 || count > maxFrames ||
        count > 16 || (!stack && (count.isEven || stops < 1 || stops > 3))) {
      throw ArgumentError('Unsupported capture settings.');
    }
    final times = List<int>.generate(count, (i) {
      final ev = stack ? 0 : (i - count ~/ 2) * stops;
      return (baseNs * math.pow(2, ev)).round();
    });
    if (times.first < minNs || times.last > maxNs ||
        (!stack && times.toSet().length != count)) {
      throw ArgumentError('Adjust shutter or EV spacing to fit the sensor range.');
    }
    return times;
  }
}

/// Capture starts at shutter press by default: [CameraSettings.delay]
/// defaults to 0 and no countdown runs. A nonzero value is only ever an
/// explicit user-selected timer (Timer choices 0/2/5 s), honored as-is.
int effectiveCaptureDelay(int requestedSeconds) {
  if (requestedSeconds < 0) {
    throw ArgumentError('Capture delay cannot be negative.');
  }
  return requestedSeconds;
}

/// Normalized tap position for metering/focus, clamped to [0, 1].
/// Returns null for degenerate sizes or non-finite input so callers can
/// fall back instead of sending invalid coordinates to the platform.
(double, double)? normalizedTap(double dx, double dy, double w, double h) {
  if (!dx.isFinite || !dy.isFinite || !w.isFinite || !h.isFinite ||
      w <= 0 || h <= 0) {
    return null;
  }
  return ((dx / w).clamp(0.0, 1.0), (dy / h).clamp(0.0, 1.0));
}

/// Panorama gyro cue: [progressDeg] is absolute yaw turned since zero,
/// [toNextDeg] is signed distance to the next uncaptured step
/// (target = (captured + 1) * step), and [overshoot] flags having passed
/// that target by more than 40% of a step (likely skipped ideal angle).
({double progressDeg, double toNextDeg, bool overshoot}) panoramaCue(
    double yawDeg, double stepDeg, int capturedSteps) {
  if (!yawDeg.isFinite || !stepDeg.isFinite || stepDeg <= 0 ||
      capturedSteps < 0) {
    throw ArgumentError('Invalid panorama cue input.');
  }
  final progress = yawDeg.abs();
  final target = (capturedSteps + 1) * stepDeg;
  final toNext = target - progress;
  return (
    progressDeg: progress,
    toNextDeg: toNext,
    overshoot: toNext < -0.4 * stepDeg,
  );
}

String shutterLabel(int ns) {
  if (ns >= 1000000000) return '${(ns / 1e9).toStringAsFixed(2)} s';
  if (ns > 250000000) return "${(ns / 1e9).toStringAsFixed(1)} s";
  return '1/${(1e9 / ns).round()} s';
}

// Nominal third-stop values. Keep every selectable value inside sensor limits.
List<int> exposureStops(int low, int high, {required bool iso}) {
  const scale = [10, 13, 16, 20, 25, 32, 40, 50, 64, 80,
    100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250,
    1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800,
    16000, 20000, 25600, 32000, 40000, 51200, 64000, 80000, 100000,
    125000, 160000, 200000, 250000, 320000, 400000, 500000, 640000, 800000, 1000000];
  final values = iso ? scale : <int>[
    for (final d in const [1000000,800000,640000,500000,400000,320000,250000,200000,160000,
      125000,100000,80000,64000,50000,40000,32000,25000,20000,16000,12800,10000,8000,
      6400,5000,4000,3200,2500,2000,1600,1250,1000,800,640,500,400,320,250,200,
      160,125,100,80,60,50,40,30,25,20,15,13,10,8,6,5,4]) (1e9 / d).round(),
    for (final ms in [300,400,500,600,800,1000,1300,1600,2000,2500,3200,
      4000,5000,6000,8000,10000,13000,15000,20000,25000,30000,40000,50000,60000])
      ms * 1000000,
  ];
  final stops = values.where((v) => v >= low && v <= high).toList();
  return stops.isEmpty ? [low] : stops;
}

int closestStop(List<int> stops, int value) => stops.reduce((a,b) =>
    value * value.toDouble() > a * b.toDouble() ? b : a);

List<String> bracketWarnings(Map record, int frame) {
  final video = record['videoStabilization'];
  final actual = record['actualAwbMode'];
  return [
    if (record['requestedAwbLock'] == true && record['awbLocked'] == false)
      'Frame $frame · Auto white balance reported unlocked',
    if (actual != null && actual != record['requestedAwbMode'])
      'Frame $frame · White balance mode differs from request',
    if (video != null && video != 0)
      'Frame $frame · Video stabilization reported active (mode $video)',
  ];
}
