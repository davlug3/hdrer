import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../raw_formats.dart';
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
    final sat = 1 + _adj.saturation;
    final warmth = math.pow(2, _adj.warmth / 4.4).toDouble();
    final offset = 255 * ((1 - contrast) * .45 + _adj.shadows * .12);
    final scale = gain * (contrast + .12 * (_adj.highlights - _adj.shadows));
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
    double max,
    ValueChanged<double> onChanged,
  ) {
    final formatted = value >= 0
        ? '+${value.toStringAsFixed(2)}'
        : value.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label),
            Text(
              formatted,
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

  @override
  Widget build(BuildContext context) {
    final file = File(widget.photo.path);
    final canRenderBitmap =
        !supportedRawName(widget.photo.path) && file.existsSync();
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
            child: canRenderBitmap
                ? ColorFiltered(
                    colorFilter: ColorFilter.matrix(_colorMatrix()),
                    child: InteractiveViewer(
                      child: Image.file(
                        file,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Center(
                          child: Icon(Icons.broken_image_outlined),
                        ),
                      ),
                    ),
                  )
                : Center(
                    child: Text('Pre-process ready (${widget.photo.fileName})'),
                  ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Preview is approximate. The master uses full-resolution linear adjustments.',
          ),
          _sliderRow(
            'Exposure (EV)',
            _adj.exposureEv,
            -3.0,
            3.0,
            (v) => setState(() => _adj.exposureEv = v),
          ),
          _sliderRow(
            'Contrast',
            _adj.contrast,
            -1.0,
            1.0,
            (v) => setState(() => _adj.contrast = v),
          ),
          _sliderRow(
            'Highlights',
            _adj.highlights,
            -1.0,
            1.0,
            (v) => setState(() => _adj.highlights = v),
          ),
          _sliderRow(
            'Shadows',
            _adj.shadows,
            -1.0,
            1.0,
            (v) => setState(() => _adj.shadows = v),
          ),
          _sliderRow(
            'Warmth / Temp',
            _adj.warmth,
            -1.0,
            1.0,
            (v) => setState(() => _adj.warmth = v),
          ),
          _sliderRow(
            'Saturation',
            _adj.saturation,
            -1.0,
            1.0,
            (v) => setState(() => _adj.saturation = v),
          ),
        ],
      ),
    );
  }
}
