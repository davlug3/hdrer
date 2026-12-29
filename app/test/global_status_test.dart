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
  test('activity reports checkpoint, operation, elapsed time and cancellation', () async {
    final job = GlobalActivity.begin('Stitching panorama');
    job.beginStage(3, 5, 'Merge / stitch');
    expect(job.checkpoint, 'Checkpoint 3/5 · Merge / stitch');
    job.describe('Multiband row strip 2/40 · tile 3/10');
    job.update(0.59);
    job.update(0.50);
    expect(job.progress, 0.59);
    expect(job.operation, 'Multiband row strip 2/40 · tile 3/10');
    job.requestCancellation();
    expect(job.cancellationRequested, isTrue);
    expect(job.elapsed, greaterThanOrEqualTo(Duration.zero));
    expect(activityTime(const Duration(seconds: 95)), '1m 35s');
    job.close();
    job.describe('Late update');
    expect(job.operation, 'Multiband row strip 2/40 · tile 3/10');
    await Future<void>.delayed(Duration.zero);
    expect(GlobalActivity.active.value, isEmpty);
  });
}
