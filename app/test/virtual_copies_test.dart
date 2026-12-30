import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/development_settings.dart';

void main() {
  test('virtual copies round trip through JSON encoding', () {
    final graded = Grade.neutral.withWheels(
        [0.5, 0, -0.25, 0.1, 0, 0, 0, 0.2, 0], 0.4, 0.25);
    final copies = [
      VirtualCopy('Original', const DevelopmentSettings(ev: 1)),
      VirtualCopy('Graded', DevelopmentSettings(grade: graded, ev: -1),
          base: [0.5, 0, 0, 0, 0, 0, 0.2], gain: 1.5),
    ];
    final decoded = decodeVirtualCopies(jsonDecode(encodeVirtualCopies(copies)));
    expect(decoded.map((c) => c.name), ['Original', 'Graded']);
    expect(decoded[1].settings.ev, -1);
    expect(decoded[1].settings.grade.wheels[0], 0.5);
    expect(decoded[1].settings.grade.film, [0.4, 0.25]);
    expect(decoded[1].base, [0.5, 0, 0, 0, 0, 0, 0.2]);
    expect(decoded[1].gain, 1.5);
    expect(decoded[0].base, isNull);
    expect(decoded[0].gain, isNull);
  });

  test('malformed copy entries are skipped, later duplicates win', () {
    final decoded = decodeVirtualCopies([
      'not-a-map',
      {'settings': {}},
      {'name': '  ', 'settings': {}},
      {'name': 'BadGrade', 'settings': {'grade': [1, 2, 3]}},
      {'name': 'First', 'settings': {'ev': 1}},
      {'name': 'First', 'settings': {'ev': 2}},
      {'name': 'BadBase', 'settings': {}, 'base': 'nope'},
      {'name': 'BadGain', 'settings': {}, 'gain': 'x'},
    ]);
    expect(decoded.map((c) => c.name), ['First']);
    expect(decoded.single.settings.ev, 2);
    expect(decodeVirtualCopies(null), isEmpty);
    expect(decodeVirtualCopies('nope'), isEmpty);
    expect(decodeVirtualCopies(const []), isEmpty);
  });
}
