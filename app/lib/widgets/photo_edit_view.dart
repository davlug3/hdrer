import 'dart:io';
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
    final gain = _adj.exposureEv == 0.0 ? 1.0 : (1.0 + _adj.exposureEv * 0.35).clamp(0.25, 2.5);
    final contrast = 1.0 + _adj.contrast * 0.6;
    final sat = (1.0 + _adj.saturation * 0.8).clamp(0.0, 2.5);
    final warmth = _adj.warmth * 0.25;
    final lift = (_adj.shadows * 0.08 + _adj.highlights * 0.04) + (1.0 - contrast) * 0.5;
    const rw = 0.2126;
    const gw = 0.7152;
    const bw = 0.0722;
    final invSat = 1.0 - sat;
    final rScale = gain * contrast * (invSat * rw + sat + warmth);
    final gScale = gain * contrast * (invSat * gw + sat);
    final bScale = gain * contrast * (invSat * bw + sat - warmth);
    final offset = lift * 255.0;
    return [
      rScale, 0, 0, 0, offset,
      0, gScale, 0, 0, offset,
      0, 0, bScale, 0, offset,
      0, 0, 0, 1, 0,
    ];
  }

  Widget _sliderRow(String label, double value, double min, double max, ValueChanged<double> onChanged) {
    final formatted = value >= 0 ? '+${value.toStringAsFixed(2)}' : value.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label),
            Text(formatted, style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
          ],
        ),
        Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = File(widget.photo.path);
    final canRenderBitmap = !supportedRawName(widget.photo.path) && file.existsSync();
    return Scaffold(
      appBar: AppBar(
        title: Text('Edit · ${widget.photo.fileName}'),
        actions: [
          TextButton(onPressed: () => setState(() => _adj.reset()), child: const Text('Reset')),
          FilledButton(onPressed: () => Navigator.of(context).pop(_adj), child: const Text('Apply')),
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
                      child: Image.file(file, fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined))),
                    ),
                  )
                : Center(child: Text('Pre-process ready (${widget.photo.fileName})')),
          ),
          const SizedBox(height: 16),
          _sliderRow('Exposure (EV)', _adj.exposureEv, -3.0, 3.0, (v) => setState(() => _adj.exposureEv = v)),
          _sliderRow('Contrast', _adj.contrast, -1.0, 1.0, (v) => setState(() => _adj.contrast = v)),
          _sliderRow('Highlights', _adj.highlights, -1.0, 1.0, (v) => setState(() => _adj.highlights = v)),
          _sliderRow('Shadows', _adj.shadows, -1.0, 1.0, (v) => setState(() => _adj.shadows = v)),
          _sliderRow('Warmth / Temp', _adj.warmth, -1.0, 1.0, (v) => setState(() => _adj.warmth = v)),
          _sliderRow('Saturation', _adj.saturation, -1.0, 1.0, (v) => setState(() => _adj.saturation = v)),
        ],
      ),
    );
  }
}
