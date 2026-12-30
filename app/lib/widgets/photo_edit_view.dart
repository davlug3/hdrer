import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'resettable_slider.dart';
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
  static PhotoAdjustments? _copied;
  static final _presets = <String, PhotoAdjustments>{
    'Neutral': PhotoAdjustments(),
    'Natural contrast': PhotoAdjustments(contrast: .2, highlights: -.15, shadows: .1),
    'Warm': PhotoAdjustments(temperature: .2, vibrance: .15),
    'Monochrome': PhotoAdjustments(saturation: -1),
    'Low-light detail': PhotoAdjustments(luminanceNr: .35, chrominanceNr: .5, sharpness: .15),
  };

  void _replace(PhotoAdjustments next) => setState(() {
    _remember();
    _adj = next.copy();
  });
  final _undo = <PhotoAdjustments>[];
  final _redo = <PhotoAdjustments>[];

  void _remember() {
    _undo.add(_adj.copy());
    if (_undo.length > 50) _undo.removeAt(0);
    _redo.clear();
  }

  void _restore(List<PhotoAdjustments> from, List<PhotoAdjustments> to) {
    if (from.isEmpty) return;
    setState(() {
      to.add(_adj.copy());
      _adj = from.removeLast();
    });
  }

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
    double defaultValue = 0,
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
              '$formatted$unitText',
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        ResettableSlider(
          defaultValue: defaultValue,
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChangeStart: (_) => setState(_remember),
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
          IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo),
            onPressed: _undo.isEmpty ? null : () => _restore(_undo, _redo)),
          IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo),
            onPressed: _redo.isEmpty ? null : () => _restore(_redo, _undo)),
          TextButton(
            onPressed: () => setState(() { _remember(); _adj.reset(); }),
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
            'Preview is approximate. Double-tap a slider to reset it. The master uses full-resolution linear adjustments.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
          Wrap(spacing: 8, runSpacing: 8, children: [
            PopupMenuButton<String>(
              tooltip: 'Apply processing preset',
              onSelected: (name) => _replace(_presets[name]!),
              itemBuilder: (_) => [for (final name in _presets.keys)
                PopupMenuItem(value: name, child: Text(name))],
              child: const Chip(label: Text('Presets')),
            ),
            OutlinedButton(onPressed: () {
              setState(() => _copied = _adj.copy());
            }, child: const Text('Copy settings')),
            OutlinedButton(onPressed: _copied == null ? null :
              () => _replace(_copied!), child: const Text('Paste settings')),
            if (widget.photo.adjustmentHistory.isNotEmpty)
              PopupMenuButton<int>(
                tooltip: 'Restore saved adjustment version',
                onSelected: (i) => _replace(widget.photo.adjustmentHistory[i]),
                itemBuilder: (_) => [
                  for (var i=widget.photo.adjustmentHistory.length-1;i>=0;i--)
                    PopupMenuItem(value:i,child:Text('Version ${i+1}')),
                ],
                child: const Chip(label: Text('Versions')),
              ),
          ]),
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
              'Texture',
              _adj.texture,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.texture = v),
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
          _toolGroup('Noise reduction and lens', [
            _sliderRow('Luminance noise reduction', _adj.luminanceNr, 0, 1,
              onChanged: (v) => setState(() => _adj.luminanceNr = v)),
            _sliderRow('Color noise reduction', _adj.chrominanceNr, 0, 1,
              onChanged: (v) => setState(() => _adj.chrominanceNr = v)),
            _sliderRow('Lens distortion', _adj.lensDistortion, -1, 1,
              onChanged: (v) => setState(() => _adj.lensDistortion = v)),
            _sliderRow('Vignette correction', _adj.lensVignette, -1, 1,
              onChanged: (v) => setState(() => _adj.lensVignette = v)),
          ]),
          _toolGroup('RGB Curves', [
            _sliderRow(
              'Red Curve',
              _adj.rgbCurveR,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.rgbCurveR = v),
            ),
            _sliderRow(
              'Green Curve',
              _adj.rgbCurveG,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.rgbCurveG = v),
            ),
            _sliderRow(
              'Blue Curve',
              _adj.rgbCurveB,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.rgbCurveB = v),
            ),
          ]),
          _toolGroup('HSL', [
            _sliderRow(
              'Hue',
              _adj.hslHue,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.hslHue = v),
            ),
            _sliderRow(
              'Saturation',
              _adj.hslSaturation,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.hslSaturation = v),
            ),
            _sliderRow(
              'Lightness',
              _adj.hslLightness,
              -1.0,
              1.0,
              onChanged: (v) => setState(() => _adj.hslLightness = v),
            ),
          ]),
          _toolGroup('Levels', [
            _sliderRow(
              'Input Black',
              _adj.levelsBlack,
              0.0,
              1.0,
              onChanged: (v) => setState(() => _adj.levelsBlack = v.clamp(0.0, _adj.levelsWhite - .01)),
            ),
            _sliderRow(
              'Gamma',
              _adj.levelsGamma,
              0.1,
              3.0,
              defaultValue: 1,
              onChanged: (v) => setState(() => _adj.levelsGamma = v),
            ),
            _sliderRow(
              'Input White',
              _adj.levelsWhite,
              0.0,
              1.0,
              defaultValue: 1,
              onChanged: (v) => setState(() => _adj.levelsWhite = v.clamp(_adj.levelsBlack + .01, 1.0)),
            ),
          ]),
          _toolGroup('Geometry', [
            SwitchListTile(
              title: const Text('Enable crop mask'),
              subtitle: const Text('Crop excludes this frame outside the selected rectangle.'),
              value: _adj.cropEnabled,
              onChanged: (v) => setState(() { _remember(); _adj.cropEnabled = v; }),
            ),
            _sliderRow(
              'Rotate (deg)',
              _adj.rotate,
              -180.0,
              180.0,
              onChanged: (v) => setState(() => _adj.rotate = v),
            ),
            _sliderRow(
              'Vertical keystone',
              _adj.perspectiveY,
              -0.45,
              0.45,
              defaultValue: 0.0,
              onChanged: (v) => setState(() => _adj.perspectiveY = v),
            ),
            _sliderRow(
              'Horizontal keystone',
              _adj.perspectiveX,
              -0.45,
              0.45,
              defaultValue: 0.0,
              onChanged: (v) => setState(() => _adj.perspectiveX = v),
            ),
            _sliderRow(
              'Crop X',
              _adj.cropX,
              0.0,
              1.0,
              onChanged: (v) => setState(() => _adj.cropX = v.clamp(0.0, 1 - _adj.cropWidth)),
            ),
            _sliderRow(
              'Crop Y',
              _adj.cropY,
              0.0,
              1.0,
              onChanged: (v) => setState(() => _adj.cropY = v.clamp(0.0, 1 - _adj.cropHeight)),
            ),
            _sliderRow(
              'Crop Width',
              _adj.cropWidth,
              0.1,
              1.0,
              defaultValue: 1 - _adj.cropX,
              onChanged: (v) => setState(() => _adj.cropWidth = v.clamp(0.1, 1 - _adj.cropX)),
            ),
            _sliderRow(
              'Crop Height',
              _adj.cropHeight,
              0.1,
              1.0,
              defaultValue: 1 - _adj.cropY,
              onChanged: (v) => setState(() => _adj.cropHeight = v.clamp(0.1, 1 - _adj.cropY)),
            ),
          ]),
        ],
      ),
    );
  }
}
