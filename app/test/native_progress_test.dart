import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/native/native_progress.dart';

void main() {
  test('parses bounded native status with Unicode and unique serial', () {
    final report = NativeProgressReport.parse('2\n12345-7\nAngle 2/4 · Merging HDR row 33/4000\n');
    expect(report?.stage, 2);
    expect(report?.serial, '12345-7');
    expect(report?.message, 'Angle 2/4 · Merging HDR row 33/4000');
    for (final invalid in ['', '5\n123-1\nInvalid\n', '2\ninvalid\nMissing\n',
      '2\n123-1\n', '2\n123-1\nUnexpected\nline\n']) {
      expect(NativeProgressReport.parse(invalid), isNull);
    }
    expect(NativeProgressReport.parse(List.filled(1025, 'x').join()), isNull);
  });

  test('reads status sidecar and tolerates missing and corrupt files', () async {
    final directory = await Directory.systemTemp.createTemp('hdrer-status-');
    try {
      expect(await NativeProgressReport.read(directory.path), isNull);
      final file = File('${directory.path}/.flutter-status');
      await file.writeAsString('2\n98765-1\nOptimizing graph-cut seams\n');
      expect((await NativeProgressReport.read(directory.path))?.message,
          'Optimizing graph-cut seams');
      await file.writeAsBytes([255, 255, 255]);
      expect(await NativeProgressReport.read(directory.path), isNull);
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
