import 'package:flutter/material.dart';
import '../development_settings.dart';
import '../display_settings.dart';
import 'resettable_slider.dart';

class DevelopResult {
  const DevelopResult(this.settings, this.radianceEv);
  final DevelopmentSettings settings;
  final double? radianceEv;
}

Future<DevelopResult?> showDevelop(BuildContext context, String title,
    DevelopmentSettings initial, {double? radianceEv}) => showDialog<DevelopResult>(
  context: context, builder: (_) => DevelopDialog(title: title, initial: initial, radianceEv: radianceEv),
);

class DevelopDialog extends StatefulWidget {
  const DevelopDialog({super.key, required this.title, required this.initial, this.radianceEv});
  final String title;
  final DevelopmentSettings initial;
  final double? radianceEv;
  @override
  State<DevelopDialog> createState() => _DevelopDialogState();
}

class _DevelopDialogState extends State<DevelopDialog> {
  late DevelopmentSettings draft = widget.initial;
  late double? radianceEv = widget.radianceEv;

  Widget slider(String label, double value, double range, ValueChanged<double> change, {bool ev = false}) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$label · ${ev ? '${value.toStringAsFixed(2)} EV' : (value*100).round().toString()}'),
      ResettableSlider(value: value, defaultValue: 0, min: -range, max: range,
        divisions: ev ? (range*8).round() : 200, onChanged: change),
    ]);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Develop · ${widget.title}'),
    scrollable: true,
    content: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (radianceEv != null) ...[
        Text('Angle radiance', style: Theme.of(context).textTheme.titleSmall),
        const Text('Correct this angle before stitching. Changes linear values and requires a new merge/stitch. Automatic overlap matching may compensate for this correction.'),
        slider('Radiance gain', radianceEv!, 3, (v) => setState(() => radianceEv = v), ev: true),
        const Divider(),
      ],
      Text('Display rendition', style: Theme.of(context).textTheme.titleSmall),
      const Text('Saved for PNG preview and TIFF export. The linear master and EXR remain unchanged.'),
      slider('Exposure', draft.ev, 6, (v) => setState(() => draft = draft.copyWith(ev: v)), ev: true),
      slider('Contrast', draft.contrast, 1, (v) => setState(() => draft = draft.copyWith(contrast: v))),
      slider('Highlights', draft.highlights, 1, (v) => setState(() => draft = draft.copyWith(highlights: v))),
      slider('Shadows', draft.shadows, 1, (v) => setState(() => draft = draft.copyWith(shadows: v))),
      slider('Whites', draft.whites, 1, (v) => setState(() => draft = draft.copyWith(whites: v))),
      slider('Blacks', draft.blacks, 1, (v) => setState(() => draft = draft.copyWith(blacks: v))),
      DropdownButtonFormField<ToneOperator>(
        key: ValueKey(draft.tone),
        initialValue: draft.tone, isExpanded: true,
        decoration: const InputDecoration(labelText: 'HDR tone mapping'),
        items: [for (final tone in ToneOperator.values) DropdownMenuItem(value: tone, child: Text(tone.label))],
        onChanged: (v) { if (v != null) setState(() => draft = draft.copyWith(tone: v)); },
      ),
      const Text('Tone mapping is only applied to HDR sources.'),
      TextButton(onPressed: () => setState(() { draft = const DevelopmentSettings(); if (radianceEv != null) radianceEv = 0; }), child: const Text('Reset all')),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, DevelopResult(draft, radianceEv)), child: const Text('Apply')),
    ],
  );
}
