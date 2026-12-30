import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/capture_plan.dart';

void main() {
  test('RAW metadata warnings distinguish AWB and video stabilization', () {
    expect(bracketWarnings({'requestedAwbLock':false,'awbLocked':false,'videoStabilization':0},1),isEmpty);
    expect(bracketWarnings({'requestedAwbLock':true,'awbLocked':false},2).single,contains('unlocked'));
    expect(bracketWarnings({'videoStabilization':1},3).single,contains('Video stabilization'));
    expect(bracketWarnings({'requestedAwbMode':5,'actualAwbMode':1},1).single,contains('mode differs'));
  });
  test('standard manual stops respect sensor limits and snap old preferences', () {
    final iso = exposureStops(87, 1090, iso: true);
    expect(iso.take(4), [100,125,160,200]);
    expect(closestStop(iso,1060),1000);
    final shutter = exposureStops(100000,1000000000,iso:false);
    expect(shutter,containsAllInOrder([1000000,2000000,4000000,8000000,16666667,1000000000]));
    expect(closestStop(shutter,8333333),8000000);
    expect(shutterLabel(8000000),'1/125 s');
    expect(exposureStops(101,110,iso:true),[101]);
  });

  test('default capture starts at shutter press; timer only when explicit', () {
    expect(effectiveCaptureDelay(0), 0);
    expect(effectiveCaptureDelay(2), 2);
    expect(effectiveCaptureDelay(5), 5);
    expect(() => effectiveCaptureDelay(-1), throwsArgumentError);
  });

  test('normalized tap clamps to unit range and rejects degenerate input', () {
    expect(normalizedTap(50, 25, 100, 100), (0.5, 0.25));
    expect(normalizedTap(-10, 250, 100, 100), (0.0, 1.0));
    expect(normalizedTap(10, 10, 0, 100), isNull);
    expect(normalizedTap(double.nan, 10, 100, 100), isNull);
    expect(normalizedTap(10, 10, 100, double.infinity), isNull);
  });

  test('panorama cue reports progress, distance to next step and overshoot', () {
    var cue = panoramaCue(0, 30, 0);
    expect(cue.progressDeg, 0);
    expect(cue.toNextDeg, 30);
    expect(cue.overshoot, isFalse);
    cue = panoramaCue(42, 30, 1);
    expect(cue.toNextDeg, 18);
    expect(cue.overshoot, isFalse);
    cue = panoramaCue(-85, 30, 1);
    expect(cue.progressDeg, 85);
    expect(cue.toNextDeg, -25);
    expect(cue.overshoot, isTrue);
    expect(() => panoramaCue(0, 0, 0), throwsArgumentError);
    expect(() => panoramaCue(double.nan, 30, 0), throwsArgumentError);
  });

  test('manual RAW bracketing works irrespective of optical stabilization support', () {
    for (final ois in [false, true]) {
      expect(rawBurstCapabilityIssue({'rawBurst': true, 'ois': ois, 'awbLock': true}, 1), isNull);
      expect(rawBurstCapabilityIssue({'rawBurst': true, 'ois': ois, 'awbLock': false}, 5), isNull);
      expect(rawBurstCapabilityIssue({'rawBurst': true, 'ois': ois, 'awbLock': false}, 1),
        contains('fixed preset'));
      expect(rawBurstCapabilityIssue({'rawBurst': false, 'ois': ois, 'awbLock': true}, 1),
        contains('manual RAW'));
    }
  });

  const sensor = SensorLimits(50, 1600, 100000, 1000000000, 5, true);
  List<int> plan({int iso=100, int ns=10000000, int count=3, int stops=2, bool stack=false}) =>
    sensor.exposures(iso:iso, baseNs:ns, count:count, stops:stops, stack:stack);

  test('Camera2 bracketing rounds, clamps, preserves order and rejects duplicates', () {
    List<int> planRaw(List<double> offsets) => sensor.rawBurstTimes(
      100, 10000000, offsets, evMin: -4, evMax: 4, evStep: .5);
    expect(planRaw([-3, 0, 3]), [2500000, 10000000, 40000000]);
    expect(planRaw([2, -.25, -2]), [40000000, 10000000, 2500000]);
    expect(() => planRaw([0, .1, 2]), throwsArgumentError);
    expect(() => planRaw([double.nan, 0]), throwsArgumentError);
    expect(sensor.rawBurstTimes(100, 10000000, [-12, 0, 12],
      evMin: 0, evMax: 0, evStep: 0), [100000, 10000000, 1000000000]);
  });
  test('brackets are centered on the manual shutter at fixed ISO', () {
    expect(plan(), [2500000,10000000,40000000]);
    expect(plan(count:5,stops:1),[2500000,5000000,10000000,20000000,40000000]);
  });
  test('stack frames have identical requested exposure', () {
    expect(plan(count:4,stack:true), List.filled(4,10000000));
  });
  test('custom EV brackets retain order and unequal spacing', () {
    expect(sensor.customExposures(100, 10000000, [1, -2, 0.5]), [20000000, 2500000, 14142136]);
    expect(() => sensor.customExposures(100, 10000000, [0, 0]), throwsArgumentError);
    expect(() => sensor.customExposures(100, 10000000, [double.nan]), throwsArgumentError);
    expect(() => sensor.customExposures(100, 10000000, [10]), throwsArgumentError);
  });
  test('ISO bracket holds shutter constant and rejects invalid gains', () {
    expect(sensor.isoSequence([100, 400, 200], 10000000), [10000000, 10000000, 10000000]);
    expect(() => sensor.isoSequence([100, 100], 10000000), throwsArgumentError);
    expect(() => sensor.isoSequence([100, 2000], 10000000), throwsArgumentError);
  });
  test('focus brackets preserve order, reject duplicates and unavailable lenses', () {
    expect(sensor.focusSequence([0.9, 0.0, 0.5]), [0.9,0.0,0.5]);
    for (final invalid in [
      [0.5], [0.1, 0.105], [0.2, 0.2], [-0.1, 1.0],
      [0.0, 1.1], [0.0, double.nan], [0.0, 0.2, 0.4, 0.6, 0.8, 1.0],
    ]) {
      expect(() => sensor.focusSequence(invalid), throwsArgumentError);
    }
    const fixed = SensorLimits(50,1600,100000,1000000000,5,false);
    expect(() => fixed.focusSequence([0.0,1.0]), throwsArgumentError);
  });
  test('never clips, drops, or duplicates an invalid bracket', () {
    for (final invalid in [
      () => plan(iso:49), () => plan(iso:1601),
      () => plan(ns:100000), () => plan(ns:1000000000),
      () => plan(count:4), () => plan(count:7), () => plan(stops:0),
    ]) { expect(invalid, throwsArgumentError); }
  });
}
