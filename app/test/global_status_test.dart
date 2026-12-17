import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/widgets/global_status.dart';

void main() {
  test('CPU uses process counter delta and total logical core capacity', () {
    expect(appCpuPercent(1000, 1400, 1000, 4), 10);
    expect(appCpuPercent(0, 1000, 1000, 1), 100);
    expect(appCpuPercent(100, 99, 1000, 4), isNull);
    expect(appCpuPercent(0, 1, 0, 4), isNull);
    expect(appCpuPercent(0, 1, 100, 0), isNull);
    expect(resourceSize(null), '—');
    expect(resourceSize(1073741824), '1.0 GiB');
  });
  test('overlapping activity leases survive other tasks ending and errors', () async {
    final first = GlobalActivity.begin('Importing');
    final second = GlobalActivity.begin('Rendering');
    await Future<void>.delayed(Duration.zero);
    expect(GlobalActivity.active.value, [first, second]);
    second.update(0.45);
    first.close();
    first.close();
    await Future<void>.delayed(Duration.zero);
    expect(GlobalActivity.active.value, [second]);
    expect(second.progress, 0.45);
    await expectLater(GlobalActivity.track<void>('Failure', () async { throw StateError('test'); }), throwsStateError);
    second.close();
    await Future<void>.delayed(Duration.zero);
    expect(GlobalActivity.active.value, isEmpty);
  });
}
