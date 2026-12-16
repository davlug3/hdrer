import 'dart:math' as math;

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
        limits.minNs < 1 || limits.maxNs <= limits.minNs || limits.maxFrames < 2) {
      throw StateError('This camera cannot capture manual RAW sequences.');
    }
    return limits;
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

String shutterLabel(int ns) {
  if (ns >= 1000000000) return '${(ns / 1e9).toStringAsFixed(2)} s';
  if (ns >= 100000000) return '${(ns / 1e6).toStringAsFixed(1)} ms';
  return '1/${(1e9 / ns).round()} s';
}
