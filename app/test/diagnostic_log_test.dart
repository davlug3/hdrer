import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/diagnostic_log.dart';

void main() {
  test('mergeTimestampedLogs sorts mixed Dart/Kotlin/native lines by time', () {
    final merged = mergeTimestampedLogs([
      '2026-12-31T10:00:02.000Z [dart] second\n2026-12-31T10:00:01.000Z [dart] first',
      '2026-12-31T10:00:03.000Z [kotlin] third\n\n',
      '2026-12-31T10:00:01.500Z [native-crash] signal=11',
    ]);
    expect(merged.split('\n'), [
      '2026-12-31T10:00:01.000Z [dart] first',
      '2026-12-31T10:00:01.500Z [native-crash] signal=11',
      '2026-12-31T10:00:02.000Z [dart] second',
      '2026-12-31T10:00:03.000Z [kotlin] third',
    ]);
    expect(mergeTimestampedLogs(const []), '');
  });

  late Directory directory;
  setUp(() async { directory = await Directory.systemTemp.createTemp('hdrer-diag-test-'); });
  tearDown(() async { await directory.delete(recursive: true); });

  test('logs survive reopening, rotate and stay bounded', () async {
    final log = DiagnosticLog(directory, limit: 256);
    for (var i = 0; i < 100; i++) { log.append('test', 'event $i'); }
    final logs = directory.listSync().whereType<File>();
    expect(logs.length, 2);
    expect(logs.map((f) => f.lengthSync()).reduce((a, b) => a+b), lessThanOrEqualTo(512));
    final reopened = DiagnosticLog(directory, limit: 256);
    expect(reopened.snapshot(), contains('event 99'));
    expect(reopened.snapshot(), isNot(contains('event 0\n')));
    reopened.clear();
    expect(reopened.snapshot(), isEmpty);
  });

  test('redacts absolute photo paths, URLs and multiline injection', () {
    final value = DiagnosticLog.sanitize('Failed /data/user/0/app/IMG.dng https://example.com/private\nother.JPG');
    expect(value, contains('[path]'));
    expect(value, contains('[url]'));
    expect(value, contains('[photo]'));
    expect(value, isNot(contains('IMG.dng')));
    expect(value, isNot(contains('\n')));
  });

  test('export contains the recorded snapshot and never deletes logs', () async {
    final log = DiagnosticLog(directory)..append('render', 'Stage completed');
    final destination = await directory.createTemp('export-');
    final report = await log.export(destination);
    expect(await report.readAsString(), log.snapshot());
    expect(log.snapshot(), contains('Stage completed'));
  });
}
