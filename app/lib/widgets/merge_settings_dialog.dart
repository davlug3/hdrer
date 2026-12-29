import 'package:flutter/material.dart';
import 'resettable_slider.dart';
import 'edit_controls.dart';
import 'dart:math' as math;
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
      double min, double max, String label, double defaultValue,
      ValueChanged<double> update) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(children: [
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall)),
        TextButton(onPressed: () async {
          final percent = title == 'Local alignment';
          final v = await enterValue(context, title, value, percent ? 0 : .01, percent ? 2 : 5,
            reset: defaultValue, factor: percent ? 100 : 1, unit: percent ? '%' : '×');
          if (mounted && v != null) update(v);
        }, child: Text(label)),
      ]),
      Text(description, style: Theme.of(context).textTheme.bodySmall),
      ResettableSlider(value: value, defaultValue: defaultValue, min: math.min(value,min), max: math.max(value,max),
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
        Text(widget.panoramaOnly ? 'Applies only to the final panorama display export.' : 'Applies only to this angle. Compare with the previous result. Stitch HDR angles together or composite angles together.'),
        const SizedBox(height: 20),
        if (!widget.panoramaOnly) ...[
        TextButton.icon(icon: const Icon(Icons.bookmarks_outlined), label: const Text('Merge presets'),
          onPressed: () async {
            final saved = await presets(context, 'merge', draft.toJson());
            if (mounted && saved != null) {
              setState(() => draft = MergeSettings.fromJson(saved).copyWith(
                radianceEv: draft.radianceEv, outputEv: draft.outputEv));
            }
          }),
        DropdownButtonFormField<MergeAlgorithm>(
          key: ValueKey(draft.algorithm),
          initialValue: draft.algorithm,
          isExpanded: true, decoration: const InputDecoration(labelText: 'Merge algorithm'),
          items: [for (final a in MergeAlgorithm.values)
            DropdownMenuItem(value: a, child: Text('${a.isHdr ? "HDR" : "Composite"} · ${a.label}', maxLines: 1, overflow: TextOverflow.ellipsis))],
          onChanged: (a) { if (a != null) setState(() => draft = draft.copyWith(algorithm: a)); },
        ),
        const SizedBox(height: 8),
        Text(switch (draft.algorithm) {
          MergeAlgorithm.reference => 'Preserve the reference frame in moving regions; useful for intentional subject timing or two exposures.',
          MergeAlgorithm.consensus => 'Recommended for handheld groups with 3+ exposures. Reject a reference outlier when a strict majority agrees.',
          MergeAlgorithm.staticHdr => 'Static scenes only. Blend all valid exposures without motion rejection; moving subjects may ghost.',
          MergeAlgorithm.average => 'Equal exposures: average valid pixels to reduce noise.',
          MergeAlgorithm.majority => 'Equal exposures: keep an observation supported by a majority.',
          MergeAlgorithm.cleanPlate => 'Equal exposures: remove transient subjects when two-thirds of frames agree.',
          MergeAlgorithm.additive => 'Sum linear intensities. Useful for accumulated light. Float EXR preserves values above white; display output may clip.',
          MergeAlgorithm.lighten => 'Take the brightest value per channel; useful for light trails.',
          MergeAlgorithm.darken => 'Take the darkest value per channel.',
          MergeAlgorithm.median => 'Per-channel median rejects transient outliers, without exposure normalization.',
          MergeAlgorithm.exposureBlend => 'Favor well-exposed pixels. Display blend, not true HDR or multiscale exposure fusion.',
          MergeAlgorithm.screen => 'Screen blend brightens without additive overflow.',
        }),
        const SizedBox(height: 16),
        control('Local alignment', '0% uses verified global alignment only. Reduce if fine details appear warped.',
          draft.localStrength, 0, 1, '${numberText(draft.localStrength * 100)}%', 1,
          (v) => setState(() => draft = draft.copyWith(localStrength: v))),
        if (draft.algorithm == MergeAlgorithm.reference || draft.algorithm == MergeAlgorithm.consensus || draft.algorithm == MergeAlgorithm.majority || draft.algorithm == MergeAlgorithm.cleanPlate) ...[
        control('Motion tolerance', 'Lower requires closer agreement; higher accepts more variation.',
          draft.motionTolerance, .5, 2, '${numberText(draft.motionTolerance)}×', 1,
          (v) => setState(() => draft = draft.copyWith(motionTolerance: v))),
        if (draft.algorithm.isHdr) SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Feather motion boundaries'),
          subtitle: const Text('Smooth compatible transitions around moving edges.'),
          value: draft.feather, onChanged: (v) => setState(() => draft = draft.copyWith(feather: v))),
        ],
        ],
        const SizedBox(height: 12),
        const Text('Exposure and tonal settings are in Develop.'),
        TextButton(onPressed: () => setState(() => draft = const MergeSettings().copyWith(outputEv: draft.outputEv, radianceEv: draft.radianceEv)),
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
