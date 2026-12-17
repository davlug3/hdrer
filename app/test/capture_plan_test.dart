import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/capture_plan.dart';

void main() {
  const sensor = SensorLimits(50, 1600, 100000, 1000000000, 5, true);
  List<int> plan({int iso=100, int ns=10000000, int count=3, int stops=2, bool stack=false}) =>
    sensor.exposures(iso:iso, baseNs:ns, count:count, stops:stops, stack:stack);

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
