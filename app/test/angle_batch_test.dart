import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/angle_batch.dart';
import 'package:hdrer_studio/studio_workflow_models.dart';

AngleMergeGroup angle(int n, {bool merged = false}) =>
    AngleMergeGroup(angleLabel: 'Angle $n', photoPaths: ['$n-a.dng', '$n-b.dng'], merged: merged);

void main() {
  test('merge all skips completed angles and completes pending ones in order', () async {
    final groups = [angle(1, merged: true), angle(2), angle(3)];
    final visited = <String>[];
    final count = await mergePendingAngles(groups, cancelled: () => false,
      merge: (group, index, total) async {
        expect(total, 2);
        expect(index, visited.length);
        visited.add(group.angleLabel);
        group.merged = true;
      });
    expect(count, 2);
    expect(visited, ['Angle 2', 'Angle 3']);
    expect(groups.every((group) => group.merged), isTrue);
  });

  test('merge all stops on cancellation without resetting completed results', () async {
    final groups = [angle(1), angle(2), angle(3)];
    var cancelled = false;
    await expectLater(mergePendingAngles(groups, cancelled: () => cancelled,
      merge: (group, index, total) async {
        group.merged = true;
        cancelled = true;
      }), throwsStateError);
    expect(groups.map((g) => g.merged), [true, false, false]);
  });

  test('merge all stops at a failed or incomplete angle', () async {
    final groups = [angle(1), angle(2), angle(3)];
    final visited = <String>[];
    await expectLater(mergePendingAngles(groups, cancelled: () => false,
      merge: (group, index, total) async {
        visited.add(group.angleLabel);
        if (index == 1) throw StateError('Storage full');
        group.merged = true;
      }), throwsStateError);
    expect(visited, ['Angle 1', 'Angle 2']);
    expect(groups.map((g) => g.merged), [true, false, false]);
    await expectLater(mergePendingAngles(groups, cancelled: () => false,
      merge: (group, index, total) async {}), throwsStateError);
  });
}
