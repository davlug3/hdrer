import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../development_settings.dart';
import '../studio_workflow_models.dart';
import '../display_settings.dart';
import '../native/engine.dart';
import '../raw_formats.dart';
import 'resettable_slider.dart';
import 'edit_controls.dart';
import 'dart:math' as math;

class DevelopResult {
  const DevelopResult(this.settings, this.radianceEv, {this.export = false, this.base});
  final DevelopmentSettings settings;
  final double? radianceEv;
  final bool export;
  final PhotoAdjustments? base;
}

Future<DevelopResult?> showDevelop(BuildContext context, String title,
    DevelopmentSettings initial, {double? radianceEv, String? project, String? photo, PhotoAdjustments? base}) =>
    Navigator.of(context).push<DevelopResult>(MaterialPageRoute(
      builder: (_) => DevelopDialog(title: title, initial: initial,
        radianceEv: radianceEv, project: project, photo: photo, base: base)));

class DevelopDialog extends StatefulWidget {
  const DevelopDialog({super.key, required this.title, required this.initial,
    this.radianceEv, this.project, this.photo, this.base});
  final PhotoAdjustments? base;
  final String title;
  final DevelopmentSettings initial;
  final double? radianceEv;
  final String? project, photo;
  @override
  State<DevelopDialog> createState() => _DevelopDialogState();
}

class _DevelopDialogState extends State<DevelopDialog> {
  late DevelopmentSettings draft = widget.initial;
  late PhotoAdjustments base = widget.base?.copy() ?? PhotoAdjustments();
  late double? gain = widget.radianceEv;
  final undo = <DevelopResult>[], redo = <DevelopResult>[];
  int panel = 0, channel = 0, curve = 0, band = 0;
  final scroll = ScrollController();
  final zoom = TransformationController();
  Timer? timer;
  Directory? temp;
  Uint8List? image;
  bool working = false, before = false, closed = false;
  int revision = 0;
  String? error;
  bool get hasSource => widget.photo != null || widget.project != null;
  late final bool hdr = widget.project != null &&
      File('${widget.project}/master/panorama.hdr').existsSync();
  DevelopResult get current => DevelopResult(draft, gain, base: base.copy());
  static const channels = ['RGB', 'Red', 'Green', 'Blue'];
  static const bands = ['Red', 'Yellow', 'Green', 'Cyan', 'Blue', 'Magenta'];
  late final panels = ['Light', 'Levels', 'Curves', 'Channels', 'HDR tone', 'Color', 'HSL', 'Detail', 'Effects', if (widget.photo != null) 'Geometry'];

  @override
  void initState() {
    super.initState();
    if (hasSource) schedule(now: true);
  }

  void schedule({bool now = false}) {
    if (!hasSource || closed) return;
    revision++;
    timer?.cancel();
    timer = Timer(Duration(milliseconds: now ? 0 : 180), render);
  }

  // Coalesce drag events and discard stale responses. Keep one resized
  // standalone input so moving a slider never reopens the RAW decoder.
  Future<void> render() async {
    if (working || closed) return;
    final id = revision;
    final recipe = before ? widget.initial : draft;
    final mode = channel;
    final native = widget.photo == null ? recipe.nativeRecipe
        : 'input ${inputRow(before ? widget.base ?? PhotoAdjustments() : base, recipe)}';
    setState(() { working = true; error = null; });
    File? file;
    try {
      final dir = temp ??= await Directory.systemTemp.createTemp('hdrer-proof-');
      var source = widget.project;
      if (widget.photo != null) {
        final proxy = File('${dir.path}/source.png');
        if (!await proxy.exists()) {
          await Engine.editor(widget.photo!, proxy.path, const DevelopmentSettings().nativeRecipe,
            supportedRawName(widget.photo!) ? 2 : 1, 1024, 0);
        }
        source = proxy.path;
      }
      if (closed || id != revision) return;
      file = File('${dir.path}/view-$id.png');
      await Engine.editor(source!, file.path, native, widget.photo == null ? 0 : 1, 1024, mode);
      final bytes = await file.readAsBytes();
      if (!closed && id == revision) setState(() => image = bytes);
    } catch (e) {
      if (!closed && id == revision) setState(() => error = e.toString());
    } finally {
      try { await file?.delete(); } on FileSystemException { /* Temporary proof. */ }
      if (closed) {
        await clean();
      } else {
        setState(() => working = false);
        if (revision != id && timer?.isActive != true) schedule(now: true);
      }
    }
  }

  Future<void> clean() async {
    try { await temp?.delete(recursive: true); } on FileSystemException { /* Temporary proof. */ }
  }

  @override
  void dispose() {
    closed = true;
    timer?.cancel();
    scroll.dispose();
    zoom.dispose();
    if (!working) unawaited(clean());
    super.dispose();
  }

  void finish(DevelopResult result) {
    timer?.cancel();
    Navigator.pop(context, result);
  }

  void checkpoint() {
    if (undo.length >= 60) undo.removeAt(0);
    undo.add(current);
    redo.clear();
  }

  void change(DevelopmentSettings value) {
    setState(() { draft = value; before = false; });
    schedule();
  }

  void history(List<DevelopResult> from, List<DevelopResult> to) {
    to.add(current);
    final next = from.removeLast();
    gain = next.radianceEv;
    base = next.base!.copy();
    change(next.settings);
  }

  Widget choices(List<String> labels, int selected, ValueChanged<int> select) =>
    Wrap(spacing: 6, runSpacing: 2, children: [
      for (var i = 0; i < labels.length; i++)
        ChoiceChip(label: Text(labels[i]), selected: i == selected, showCheckmark: false,
          onSelected: (_) => setState(() => select(i))),
    ]);

  final ranges = <String, (double, double)>{};

  Future<void> openPresets() async {
    final saved = await presets(context, 'development', {
      'recipe': draft.nativeRecipe,
      if (widget.photo != null) 'base': base.values,
      if (gain != null) 'gain': gain!,
    });
    if (!mounted || saved == null) return;
    final next = DevelopmentSettings.parse(saved['recipe'] as String);
    checkpoint();
    if (widget.photo != null && saved['base'] is List) {
      base = PhotoAdjustments.fromValues((saved['base'] as List).cast<num>());
    }
    if (gain != null && saved['gain'] is num) gain = (saved['gain'] as num).toDouble();
    ranges.clear();
    change(next);
  }

  Widget slider(String label, double value, ValueChanged<double> update,
      {double min = -1, double max = 1, double reset = 0, String unit = '', double factor = 100,
       double floor = -10, double ceiling = 10, int? index}) {
    final key = '$panel-$label-$index';
    final prior = ranges[key];
    final lo = math.max(floor, math.min(value, prior?.$1 ?? min));
    final hi = math.min(ceiling, math.max(value, prior?.$2 ?? max));
    ranges[key] = (lo, hi);
    final shown = numberText(double.parse((value*factor).toStringAsFixed(3)));
    final field = TextButton(
      key: ValueKey('type-$label'),
      style: TextButton.styleFrom(minimumSize: const Size(58, 36),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest),
      onPressed: () async {
        final v = await enterValue(context, label, value, floor, ceiling, factor: factor, unit: unit);
        if (!mounted || v == null || v == value) return;
        checkpoint();
        update(v);
      },
      child: Text('$shown$unit'));
    final bar = ResettableSlider(key: ValueKey(key), value: value, defaultValue: reset,
      min: lo, max: hi, onChangeStart: (_) => checkpoint(), onChanged: update);
    return Padding(padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Expanded(flex: 4, child: Text(label)),
        Expanded(flex: 6, child: bar),
        field,
      ]));
  }

  Widget grade(int i, String label, {double factor = 100, String unit = ''}) {
    final v = draft.grade.values;
    final floor = i == 2 ? math.min(v[2], v[0]+.000001) : Grade.floorFor(i);
    final ceiling = i == 0 ? math.max(v[0], v[2]-.000001) : Grade.ceilingFor(i);
    return slider(label, v[i],
      (value) => change(draft.copyWith(grade: draft.grade.change(i, value))),
      min: Grade.minimum(i), max: Grade.maximum(i), floor: floor, ceiling: ceiling,
      reset: Grade.neutral.values[i], factor: factor, unit: unit, index: i);
  }

  List<Widget> controls() {
    final v = draft.grade.values;
    switch (panel) {
      case 0: return [
        slider('Exposure', draft.ev, (a) => change(draft.copyWith(ev: a)),
          min: -6, max: 6, floor: -24, ceiling: 24, factor: 1, unit: ' EV'),
        slider('Contrast', draft.contrast, (a) => change(draft.copyWith(contrast: a))),
        slider('Highlights', draft.highlights, (a) => change(draft.copyWith(highlights: a))),
        slider('Shadows', draft.shadows, (a) => change(draft.copyWith(shadows: a))),
        slider('Whites', draft.whites, (a) => change(draft.copyWith(whites: a))),
        slider('Blacks', draft.blacks, (a) => change(draft.copyWith(blacks: a))),
        if (gain != null) ...[
          const Divider(),
          const Text('Radiance gain changes the angle before stitching and requires a new merge. It is excluded from this preview.'),
          slider('Radiance gain', gain!, (a) => setState(() => gain = a),
            min: -3, max: 3, floor: -16, ceiling: 16, factor: 1, unit: ' EV'),
        ],
      ];
      case 1: return [
        grade(0, 'Input black', factor: 255),
        grade(1, 'Midtone gamma', factor: 1),
        grade(2, 'Input white', factor: 255),
      ];
      case 2:
        final start = 18 + curve * 5;
        return [
          choices(channels, curve, (i) => curve = i),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, box) {
            void drag(Offset point) {
              final node = (4 * point.dx / box.maxWidth).round().clamp(0, 4).toInt();
              final a = (1 - point.dy / 150).clamp(0.0, 1.0).toDouble();
              change(draft.copyWith(grade: draft.grade.change(start + node, a)));
            }
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) { checkpoint(); drag(d.localPosition); },
              onPanUpdate: (d) => drag(d.localPosition),
              onTapUp: (d) { checkpoint(); drag(d.localPosition); },
              child: CustomPaint(size: Size(box.maxWidth, 150), painter: _CurvePainter(
                v.sublist(start, start+5), [Theme.of(context).colorScheme.primary,
                Colors.redAccent, Colors.green, Colors.blueAccent][curve],
                Theme.of(context).colorScheme.outlineVariant)),
            );
          }),
          const SizedBox(height: 14),
          for (var i = 0; i < 5; i++) grade(start+i, '${channels[curve]} · ${i*25}% input', factor: 255),
        ];
      case 3: return [
        const Text('Channel preview only. Exports always include all three channels.'),
        choices(channels, channel, (i) { channel = i; schedule(now: true); }),
        const SizedBox(height: 12),
        for (var i = 0; i < 3; i++) grade(15+i, '${channels[i+1]} gain', factor: 1, unit: ' EV'),
      ];
      case 4: return [
        DropdownButtonFormField<ToneOperator>(
          key: ValueKey(draft.tone), initialValue: draft.tone, isExpanded: true,
          decoration: const InputDecoration(labelText: 'Tone mapping'),
          items: [for (final tone in ToneOperator.values) DropdownMenuItem(value: tone, child: Text(tone.label))],
          onChanged: (tone) {
            if (tone == null) return;
            checkpoint();
            change(draft.copyWith(tone: tone, grade: !hdr && v[14] == 0 ? draft.grade.change(14, 1) : draft.grade));
          }),
        const SizedBox(height: 12),
        if (!hdr) ...[
          grade(14, 'Tone mix', unit: '%'),
          const Text('Applies a tone curve to an SDR image. Clipped highlights cannot be recovered.'),
        ] else const Text('Tone mapping uses the linear HDR merge. The master stays unchanged.'),
      ];
      case 5: return [grade(3,'Temperature'),grade(4,'Tint'),grade(5,'Vibrance'),grade(6,'Saturation')];
      case 6: return [
        choices(bands, band, (i) => band = i),
        const SizedBox(height: 12),
        grade(38+3*band, 'Hue', factor: 60, unit: '°'),
        grade(39+3*band, 'Saturation'), grade(40+3*band, 'Lightness'),
      ];
      case 7: return [
        grade(7,'Clarity'),grade(8,'Texture'),grade(9,'Sharpening'),
        grade(10,'Luminance noise reduction'),grade(11,'Color noise reduction'),
      ];
      case 9: return [
        slider('Rotation', base.rotate, (a) { base.rotate = a; change(draft); },
          min: -180, max: 180, floor: -36000, ceiling: 36000, factor: 1, unit: '°'),
        slider('Lens distortion', base.lensDistortion, (a) { base.lensDistortion = a; change(draft); }),
        SwitchListTile(title: const Text('Crop mask'), value: base.cropEnabled,
          onChanged: (enabled) {
            checkpoint();
            base.cropEnabled = enabled;
            base.cropX = base.cropX.clamp(0.0, 1-base.cropWidth).toDouble();
            base.cropY = base.cropY.clamp(0.0, 1-base.cropHeight).toDouble();
            change(draft);
          }),
        if (base.cropEnabled) ...[
          const Text('Outside the mask, other exposures can contribute. A single PNG shows black there.'),
          slider('Width', base.cropWidth, (a) {
            base.cropWidth = a;
            base.cropX = base.cropX.clamp(0.0, 1-a).toDouble();
            change(draft);
          }, min: .001, floor: .000001, ceiling: 1, reset: 1, unit: '%'),
          slider('Height', base.cropHeight, (a) {
            base.cropHeight = a;
            base.cropY = base.cropY.clamp(0.0, 1-a).toDouble();
            change(draft);
          }, min: .001, floor: .000001, ceiling: 1, reset: 1, unit: '%'),
          slider('Left', base.cropX, (a) { base.cropX = a; change(draft); },
            min: 0, floor: 0, ceiling: 1-base.cropWidth, max: 1-base.cropWidth, unit: '%'),
          slider('Top', base.cropY, (a) { base.cropY = a; change(draft); },
            min: 0, floor: 0, ceiling: 1-base.cropHeight, max: 1-base.cropHeight, unit: '%'),
        ],
      ];
      default: return [grade(12,'Dehaze'),grade(13,'Vignette')];
    }
  }

  Widget preview() => ColoredBox(color: Colors.black, child: Stack(fit: StackFit.expand, children: [
    if (image != null) InteractiveViewer(transformationController: zoom, maxScale: 12,
      child: Image.memory(image!, fit: BoxFit.contain, gaplessPlayback: true)),
    if (working) const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator()),
    if (error != null) Center(child: ColoredBox(color: Colors.black87, child: TextButton(
      onPressed: () => schedule(now: true), child: Text('$error · Retry')))),
    Positioned(left: 8, top: 8, child: DecoratedBox(decoration: BoxDecoration(
      color: Colors.black54, borderRadius: BorderRadius.circular(4)),
      child: Padding(padding: const EdgeInsets.all(5),
        child: Text('${before ? "Before" : "Preview"}${channel == 0 ? "" : " · ${channels[channel]}"}',
          style: const TextStyle(color: Colors.white, fontSize: 12))))),
    Positioned(right: 4, bottom: 4, child: IconButton(
      tooltip: 'Fit image', color: Colors.white, icon: const Icon(Icons.fit_screen),
      onPressed: () => zoom.value = Matrix4.identity())),
  ]));

  Widget tools() => Column(children: [
    SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        for (var i = 0; i < panels.length; i++)
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
            label: Text(panels[i]), selected: panel == i, showCheckmark: false,
            onSelected: (_) {
              setState(() {
                panel = i;
                if (i != 3 && channel != 0) { channel = 0; schedule(now: true); }
              });
              if (scroll.hasClients) scroll.jumpTo(0);
            })),
      ])),
    Expanded(child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(12,4,12,16),
      children: [
        ...controls(),
        if (widget.photo != null && base.values.take(28).join(' ') !=
            PhotoAdjustments().values.take(28).join(' ')) ...[
          const Text('Earlier input corrections are included. Reset all clears them too.'),
        ],
        Text(widget.photo == null ? 'Applied to PNG and TIFF. Linear master and EXR stay unchanged.'
            : 'Edits apply to this photo before merging and to its 16-bit PNG export.',
          style: Theme.of(context).textTheme.bodySmall),
        TextButton(onPressed: () {
          checkpoint(); ranges.clear(); base = PhotoAdjustments(); gain = gain == null ? null : 0; change(const DevelopmentSettings());
        }, child: const Text('Reset all')),
      ])),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title, overflow: TextOverflow.ellipsis), actions: [
      IconButton(tooltip: 'Presets', icon: const Icon(Icons.bookmarks_outlined), onPressed: openPresets),
      IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: undo.isEmpty ? null : () => history(undo, redo)),
      IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo), onPressed: redo.isEmpty ? null : () => history(redo, undo)),
      if (hasSource) IconButton(tooltip: 'Compare with saved', isSelected: before,
        icon: const Icon(Icons.compare), onPressed: () { setState(() => before = !before); schedule(now: true); }),
    ]),
    body: SafeArea(child: LayoutBuilder(builder: (context, size) {
      if (!hasSource) return Column(children: [
        const Padding(padding: EdgeInsets.all(12), child: Text('Settings will apply when the render finishes.')),
        Expanded(child: tools()),
      ]);
      if (size.maxWidth > 700 || size.maxWidth > size.maxHeight * 1.4) {
        return Row(children: [Expanded(flex: 5, child: preview()), Expanded(flex: 4, child: tools())]);
      }
      return Column(children: [Expanded(flex: 4, child: preview()), Expanded(flex: 5, child: tools())]);
    })),
    bottomNavigationBar: SafeArea(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Wrap(alignment: WrapAlignment.end, spacing: 8, children: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (widget.photo != null) OutlinedButton(onPressed: working ? null : () =>
          finish(DevelopResult(draft, gain, export: true, base: base.copy())), child: const Text('Save & export')),
        FilledButton(onPressed: working ? null : () => finish(current), child: const Text('Apply')),
      ]))),
  );
}

class _CurvePainter extends CustomPainter {
  _CurvePainter(this.values, this.color, this.grid);
  final List<double> values;
  final Color color, grid;
  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()..color = grid;
    for (var i = 0; i <= 4; i++) {
      final x = size.width*i/4, y = size.height*i/4;
      canvas.drawLine(Offset(x,0),Offset(x,size.height),brush);
      canvas.drawLine(Offset(0,y),Offset(size.width,y),brush);
    }
    canvas.drawLine(Offset(0,size.height),Offset(size.width,0),brush);
    brush..color = color..strokeWidth = 2;
    Offset? previous;
    for (var i = 0; i < 5; i++) {
      final point = Offset(i*size.width/4, (1-values[i].clamp(0.0,1.0).toDouble())*size.height);
      if (previous != null) canvas.drawLine(previous,point,brush);
      canvas.drawCircle(point,5,brush);
      previous = point;
    }
  }
  @override
  bool shouldRepaint(_CurvePainter old) => old.values != values || old.color != color || old.grid != grid;
}
