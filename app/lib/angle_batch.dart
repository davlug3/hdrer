import 'studio_workflow_models.dart';

/// Process pending angles in order. A failure/cancellation leaves previously
/// completed angle results intact and never starts the next angle.
Future<int> mergePendingAngles(
  List<AngleMergeGroup> groups, {
  required bool Function() cancelled,
  required Future<void> Function(AngleMergeGroup group, int index, int total) merge,
}) async {
  final pending = groups.where((group) => !group.merged).toList();
  for (var index = 0; index < pending.length; index++) {
    if (cancelled()) throw StateError('Merge all cancelled. Completed angles preserved.');
    final group = pending[index];
    await merge(group, index, pending.length);
    if (!group.merged) throw StateError('${group.angleLabel} did not finish. Resume merge all to continue.');
  }
  return pending.length;
}
