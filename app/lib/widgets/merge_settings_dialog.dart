import 'package:flutter/material.dart';
import '../merge_settings.dart';

Future<MergeSettings?> showMergeSettings(BuildContext context,
    MergeSettings initial, {bool remerge = false, String title = 'HDR processing', bool panoramaOnly = false}) =>
  showDialog<MergeSettings>(
    context: context,
    builder: (_) => MergeSettingsDialog(initial: initial, remerge: remerge, title: title, panoramaOnly: panoramaOnly),
  );

class MergeSettingsDialog extends StatefulWidget {
  const MergeSettingsDialog({super.key, required this.initial, this.remerge = false, this.title = 'HDR processing', this.panoramaOnly = false});
  final MergeSettings initial;
  final bool remerge, panoramaOnly;
  final String title;
  @override
  State<MergeSettingsDialog> createState() => _MergeSettingsDialogState();
}

class _MergeSettingsDialogState extends State<MergeSettingsDialog> {
  late MergeSettings draft = widget.initial;

  Widget control(String title, String description, double value,
      double min, double max, int divisions, String label,
      ValueChanged<double> update) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('$title · $label', style: Theme.of(context).textTheme.titleSmall),
      Text(description, style: Theme.of(context).textTheme.bodySmall),
      Slider(value: value, min: min, max: max, divisions: divisions,
        label: label, onChanged: update),
    ],
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: SizedBox(width: 420, child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.panoramaOnly ? 'Applies only to the final panorama display export.' : 'Applies only to this angle. Its previous result stays available for comparison. The panorama uses these merge settings.'),
        const SizedBox(height: 20),
        if (!widget.panoramaOnly) ...[
        DropdownButtonFormField<MergeAlgorithm>(
          key: ValueKey(draft.algorithm),
          initialValue: draft.algorithm,
          isExpanded: true, decoration: const InputDecoration(labelText: 'HDR algorithm'),
          items: [for (final a in MergeAlgorithm.values)
            DropdownMenuItem(value: a, child: Text(a.label))],
          onChanged: (a) { if (a != null) setState(() => draft = draft.copyWith(algorithm: a)); },
        ),
        const SizedBox(height: 8),
        Text(switch (draft.algorithm) {
          MergeAlgorithm.reference => 'Preserve the reference frame in moving regions; useful for intentional subject timing or two exposures.',
          MergeAlgorithm.consensus => 'Recommended for handheld groups with 3+ exposures. Reject a reference outlier when a strict majority agrees.',
          MergeAlgorithm.staticHdr => 'Static scenes only. Blend all valid exposures without motion rejection; moving subjects may ghost.',
        }),
        const SizedBox(height: 16),
        control('Local alignment', '0% uses verified global alignment only. Reduce if fine details appear warped.',
          draft.localStrength, 0, 1, 10, '${(draft.localStrength * 100).round()}%',
          (v) => setState(() => draft = draft.copyWith(localStrength: v))),
        if (draft.algorithm != MergeAlgorithm.staticHdr) ...[
        control('Motion tolerance', 'Lower rejects more disagreement; higher blends more exposures but may leave ghosts.',
          draft.motionTolerance, .5, 2, 15, '${draft.motionTolerance.toStringAsFixed(1)}×',
          (v) => setState(() => draft = draft.copyWith(motionTolerance: v))),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Feather motion boundaries'),
          subtitle: const Text('Smooth compatible transitions around moving edges.'),
          value: draft.feather, onChanged: (v) => setState(() => draft = draft.copyWith(feather: v))),
        ],
        ],
        const SizedBox(height: 12),
        control('Output exposure', 'Changes the tone-mapped PNG and TIFF, not the scene-linear HDR or EXR.',
          draft.outputEv, -3, 3, 24, '${draft.outputEv >= 0 ? '+' : ''}${draft.outputEv.toStringAsFixed(2)} EV',
          (v) => setState(() => draft = draft.copyWith(outputEv: v))),
        TextButton(onPressed: () => setState(() => draft = widget.panoramaOnly ? draft.copyWith(outputEv: 0) : const MergeSettings()),
          child: const Text('Restore defaults')),
      ],
    )),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, draft),
        child: Text(widget.remerge ? 'Apply & remerge' : 'Apply settings')),
    ],
  );
}
