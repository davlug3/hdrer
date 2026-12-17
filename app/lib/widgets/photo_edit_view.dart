import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'full_photo_preview.dart';
import '../studio_workflow_models.dart';

class PhotoEditView extends StatefulWidget {
  const PhotoEditView({super.key, required this.photo});
  final ImportedPhotoItem photo;

  @override
  State<PhotoEditView> createState() => _PhotoEditViewState();
}

class _PhotoEditViewState extends State<PhotoEditView> {
  late PhotoAdjustments _adj;

  @override
  void initState() {
    super.initState();
    _adj = widget.photo.adjustments.copy();
  }

  List<double> _colorMatrix() {
    // Screen-space approximation. Full-resolution merging works in linear light.
    final gain = math.pow(2, _adj.exposureEv / 2.2).toDouble();
    final contrast = 1.0 + _adj.contrast * .5;
    final sat = 1 + _adj.saturation + _adj.vibrance * .3;
    final warmth = math.pow(2, (_adj.warmth + _adj.temperature) / 4.4).toDouble();
    final offset = 255 * ((1 - contrast) * .45 + _adj.shadows * .12 + _adj.blacks * .08);
    final scale = gain * (contrast + .12 * (_adj.highlights - _adj.shadows) + .08 * (_adj.whites - _adj.blacks));
    final balance = [warmth, 1.0, 1 / warmth];
    const weights = [.2126, .7152, .0722];
    return [
      for (var row = 0; row < 3; row++) ...[
        for (var col = 0; col < 3; col++)
          scale *
              balance[col] *
              ((1 - sat) * weights[col] + (row == col ? sat : 0)),
        0,
        offset,
      ],
      0,
      0,
      0,
      1,
      0,
    ];
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max, {
    required ValueChanged<double> onChanged,
    String? unit,
  }) {
    final formatted = value >= 0 ? '+${value.toStringAsFixed(2)}' : value.toStringAsFixed(2);
    final unitText = unit != null ? ' $unit' : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label),
            Text(
              '${formatted}${unitText}',
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _toolGroup(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12,
            letterSpacing: .4,
          ),
        ),
        const SizedBox(height: 8),
        ...children,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Edit · ${widget.photo.fileName}'),
        actions: [
          TextButton(
            onPressed: () => setState(() => _adj.reset()),
            child: const Text('Reset'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_adj),
            child: const Text('Apply'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            height: 240,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            clipBehavior: Clip.antiAlias,
            child: FullPhotoPreview(path: widget.photo.path, colorMatrix: _colorMatrix()),
          ),
          const SizedBox(height: 16),
          const Text(
            'Preview is approximate. The master uses full-resolution linear adjustments.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
          _toolGroup('Basic', [
            _sliderRow(
              'Exposure (EV)',
              _adj.exposureEv,
              -3.0,
              3.0,
              onChanged: (v) => setState(() => _adj.exposureEv = v),
              unit: 'EV',
            ),
            _sliderRow(
              'Contrast',
              _adj.contrast,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.contrast = v),
            ),
            _sliderRow(
              'Highlights',
              _adj.highlights,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.highlights = v),
            ),
            _sliderRow(
              'Shadows',
              _adj.shadows,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.shadows = v),
            ),
            _sliderRow(
              'Whites',
              _adj.whites,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.whites = v),
            ),
            _sliderRow(
              'Blacks',
              _adj.blacks,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.blacks = v),
            ),
          ]),
          _toolGroup('Color', [
            _sliderRow(
              'Temperature',
              _adj.temperature,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.temperature = v),
            ),
            _sliderRow(
              'Tint',
              _adj.tint,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.tint = v),
            ),
            _sliderRow(
              'Vibrance',
              _adj.vibrance,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.vibrance = v),
            ),
            _sliderRow(
              'Saturation',
              _adj.saturation,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.saturation = v),
            ),
          ]),
          _toolGroup('Detail', [
            _sliderRow(
              'Clarity',
              _adj.clarity,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.clarity = v),
            ),
            _sliderRow(
              'Dehaze',
              _adj.dehaze,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.dehaze = v),
            ),
            _sliderRow(
              'Sharpness',
              _adj.sharpness,
              0.0,
              1.0,
              onChanged: (v) => setState(() => _adj.sharpness = v),
            ),
          ]),
        ],
      ),
    );
  }
}
