import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../development_settings.dart';
import '../studio_workflow_models.dart';
import '../display_settings.dart';
import '../native/engine.dart';
import '../raw_formats.dart';
import 'resettable_slider.dart';
import 'edit_controls.dart';
import 'dart:math' as math;

part 'local_tools.dart';

class DevelopResult {
  const DevelopResult(this.settings, this.radianceEv, {this.export = false, this.base});
  final DevelopmentSettings settings;
  final double? radianceEv;
  final bool export;
  final PhotoAdjustments? base;
}

Future<DevelopResult?> showDevelop(BuildContext context, String title,
    DevelopmentSettings initial, {double? radianceEv, String? project, String? photo,
    PhotoAdjustments? base, String? scope}) async {
  final target = scope ?? photo ?? project;
  final prefs = target == null ? null : await SharedPreferences.getInstance();
  if (!context.mounted) return null;
  return Navigator.of(context).push<DevelopResult>(MaterialPageRoute(
    builder: (_) => DevelopDialog(title: title, initial: initial,
      prefs: prefs, draftKey: 'editor.draft.v1.$target',
      radianceEv: radianceEv, project: project, photo: photo, base: base)));
}

class DevelopDialog extends StatefulWidget {
  const DevelopDialog({super.key, required this.title, required this.initial,
    this.radianceEv, this.project, this.photo, this.base, this.prefs, this.draftKey = ''});
  final SharedPreferences? prefs;
  final String draftKey;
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
  int knot=0, layer=0;
  bool editingMask=true, erase=false;
  bool healMode = false;
  double healRadius = .06;
  Offset? healSource;
  int maskView=1, picker=0, renderedMode=0;
  bool get picking => picker!=0 && panel==10 && !before && layers.isNotEmpty && layers[layer][0]==5;
  void redraw(VoidCallback f) => setState(f);
  int panel = 0, channel = 0, curve = 0, band = 0;
  final scroll = ScrollController();
  final zoom = TransformationController();
  Timer? timer, saveTimer;
  bool dirty = false, finished = false;
  String get original => jsonEncode([widget.initial.nativeRecipe, widget.radianceEv, widget.base?.values]);

  void queueSave() {
    dirty = true;
    saveTimer?.cancel();
    if (widget.prefs != null) saveTimer = Timer(const Duration(milliseconds: 250), saveDraft);
  }

  void saveDraft() {
    final prefs = widget.prefs;
    if (finished || !dirty || prefs == null) return;
    unawaited(prefs.setString(widget.draftKey, jsonEncode({
      'original': original, 'recipe': draft.nativeRecipe, 'base': base.values, 'gain': gain,
    })));
  }

  void restoreDraft() {
    final data = widget.prefs?.getString(widget.draftKey);
    if (data == null) return;
    try {
      final saved = jsonDecode(data) as Map;
      if (saved['original'] != original) return;
      final recipe = DevelopmentSettings.parse(saved['recipe'] as String);
      final restored = PhotoAdjustments.fromValues((saved['base'] as List).cast<num>());
      final ev = (saved['gain'] as num?)?.toDouble();
      if ((ev == null) != (widget.radianceEv == null) || (ev != null && ev.abs()>16)) return;
      checkpoint();
      draft = recipe;
      base = restored;
      gain = ev;
      dirty = true;
    } catch (_) {
      // Invalid recovery data must never prevent opening the saved edit.
    }
  }

  void cancelEdit() {
    finished = true;
    saveTimer?.cancel();
    unawaited(widget.prefs?.remove(widget.draftKey));
    Navigator.pop(context);
  }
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
  late final panels = ['Light', 'Levels', 'Curves', 'Channels', 'HDR tone', 'Color', 'HSL', 'Detail', 'Effects', 'Geometry', 'Masks'];

  @override
  void initState() {
    super.initState();
    restoreDraft();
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
    final mode = picking ? 28 : panel==10 && maskView!=0 && !before && recipe.grade.layers.isNotEmpty
        ? (maskView==2?16:4)+layer : channel;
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
      if (!closed && id == revision) setState(() { image = bytes; renderedMode=mode; });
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
    saveTimer?.cancel();
    saveDraft();
    closed = true;
    timer?.cancel();
    scroll.dispose();
    zoom.dispose();
    if (!working) unawaited(clean());
    super.dispose();
  }

  void finish(DevelopResult result) {
    timer?.cancel();
    finished = true;
    saveTimer?.cancel();
    unawaited(widget.prefs?.remove(widget.draftKey));
    Navigator.pop(context, result);
  }

  void checkpoint() {
    if (undo.length >= 60) undo.removeAt(0);
    undo.add(current);
    redo.clear();
  }

  void change(DevelopmentSettings value) {
    setState(() {
      draft = value; before = false; picker=0;
      if (layer>=value.grade.layers.length) layer=math.max(0,value.grade.layers.length-1);
    });
    queueSave();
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

  String get _copiesKey => '${widget.draftKey}.copies.v1';

  List<VirtualCopy> _loadCopies() {
    final raw = widget.prefs?.getString(_copiesKey);
    if (raw == null) return const [];
    try {
      return decodeVirtualCopies(jsonDecode(raw));
    } catch (_) {
      return const [];
    }
  }

  Future<bool> _saveCopies(List<VirtualCopy> copies) async {
    final prefs = widget.prefs;
    if (prefs == null) return false;
    return prefs.setString(_copiesKey, encodeVirtualCopies(copies));
  }

  Future<void> openCopies() async {
    var copies = _loadCopies();
    var error = '';
    var writing = false;
    final chosen = await showDialog<VirtualCopy>(context: context, builder: (dialog) =>
      StatefulBuilder(builder: (context, refresh) {
        Future<void> persist(List<VirtualCopy> next) async {
          refresh(() => writing = true);
          final ok = await _saveCopies(next);
          if (!context.mounted) return;
          refresh(() {
            writing = false;
            if (ok) {
              copies = next;
            } else {
              error = 'Could not save copies';
            }
          });
        }
        Future<String?> promptName(String title, String initial) => showDialog<String>(
          context: context,
          builder: (c) {
            var text = initial;
            return AlertDialog(
              title: Text(title),
              content: TextFormField(initialValue: initial, autofocus: true, maxLength: 60,
                onChanged: (v) => text = v.trim()),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, text), child: const Text('Save')),
              ]);
          });
        return AlertDialog(scrollable: true, title: const Text('Virtual copies'),
          content: SizedBox(width: 330, child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Named snapshots of this photo/project settings. The saved result is unchanged until you apply and save a copy.',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            if (error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8),
              child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            FilledButton.icon(
              onPressed: writing ? null : () async {
                final name = await promptName('Save virtual copy', 'Copy ${copies.length + 1}');
                if (!context.mounted || name == null || name.isEmpty) return;
                if (copies.any((c) => c.name == name)) {
                  refresh(() => error = 'A copy named “$name” already exists');
                  return;
                }
                await persist([...copies, VirtualCopy(name, draft,
                  base: widget.photo != null ? base.values : null,
                  gain: gain)]);
              },
              icon: const Icon(Icons.save_outlined), label: const Text('Save current as copy')),
            for (final copy in copies)
              ListTile(contentPadding: EdgeInsets.zero, title: Text(copy.name),
                onTap: writing ? null : () => Navigator.pop(dialog, copy),
                trailing: PopupMenuButton<String>(enabled: !writing, tooltip: 'Manage ${copy.name}',
                  itemBuilder: (_) => [for (final a in ['Apply', 'Rename', 'Delete'])
                    PopupMenuItem(value: a, child: Text(a))],
                  onSelected: (action) async {
                    if (action == 'Apply') {
                      Navigator.pop(dialog, copy);
                    } else if (action == 'Delete') {
                      await persist(copies.where((c) => c.name != copy.name).toList());
                    } else {
                      final renamed = await promptName('Rename copy', copy.name);
                      if (!context.mounted || renamed == null || renamed.isEmpty ||
                          copies.any((c) => c.name == renamed)) {
                        if (context.mounted) refresh(() => error = 'Choose an unused copy name');
                        return;
                      }
                      await persist([
                        for (final c in copies)
                          c.name == copy.name
                              ? VirtualCopy(renamed, c.settings, base: c.base, gain: c.gain)
                              : c,
                      ]);
                    }
                  })),
            if (copies.isEmpty) const Padding(padding: EdgeInsets.only(top: 12),
              child: Text('No copies yet.')),
          ])),
          actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))]);
      }));
    if (!mounted || chosen == null) return;
    checkpoint();
    if (widget.photo != null && chosen.base != null) {
      base = PhotoAdjustments.fromValues(chosen.base!.cast<num>());
    }
    if (gain != null && chosen.gain != null) gain = chosen.gain;
    ranges.clear();
    change(chosen.settings);
  }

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
      style: TextButton.styleFrom(minimumSize: const Size(60, 30), tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest),
      onPressed: () async {
        final v = await enterValue(context, label, value, floor, ceiling, factor: factor, unit: unit, reset: reset);
        if (!mounted || v == null || v == value) return;
        checkpoint();
        update(v);
      },
      child: Text('$shown$unit'));
    final bar = ResettableSlider(key: ValueKey(key), value: value, defaultValue: reset,
      min: lo, max: hi, onChangeStart: (_) => checkpoint(), onChanged: update);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Text(label, style: Theme.of(context).textTheme.labelLarge)),
        Tooltip(message: 'Type a value or reset', child: field),
      ]),
      bar,
    ]);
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

  List<double> _wheelsNow() => draft.grade.wheels.length == 9
      ? [...draft.grade.wheels]
      : List<double>.filled(9, 0.0);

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
          slider('Radiance gain', gain!, (a) { setState(() => gain = a); queueSave(); },
            min: -3, max: 3, floor: -16, ceiling: 16, factor: 1, unit: ' EV'),
        ],
      ];
      case 1: return [
        grade(0, 'Input black', factor: 255),
        grade(1, 'Midtone gamma', factor: 1),
        grade(2, 'Input white', factor: 255),
      ];
      case 2: return curvesPanel();
      case 10: return maskPanel();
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
      case 5: return [
        grade(3,'Temperature'),grade(4,'Tint'),grade(5,'Vibrance'),grade(6,'Saturation'),
        const Divider(),
        const Text('Color wheels'),
        for (var k = 0; k < 9; k++)
          slider('${['Lift','Gamma','Gain'][k ~/ 3]} ${'RGB'[k % 3]}',
            _wheelsNow()[k],
            (value) {
              final next = _wheelsNow()..[k] = value;
              final film = draft.grade.film.length == 2 ? draft.grade.film : const [0.0, 0.0];
              change(draft.copyWith(grade: draft.grade.withWheels(next, film[0], film[1])));
            },
            min: -1, max: 1, floor: -1, ceiling: 1, reset: 0, factor: 1, index: 100 + k),
        const Divider(),
        const Text('Film'),
        slider('Grain',
          draft.grade.film.length == 2 ? draft.grade.film[0] : 0.0,
          (value) => change(draft.copyWith(grade: draft.grade.withWheels(_wheelsNow(), value,
              draft.grade.film.length == 2 ? draft.grade.film[1] : 0.0))),
          min: 0, max: 1, floor: 0, ceiling: 1, reset: 0, index: 200),
        slider('Halation',
          draft.grade.film.length == 2 ? draft.grade.film[1] : 0.0,
          (value) => change(draft.copyWith(grade: draft.grade.withWheels(_wheelsNow(),
              draft.grade.film.length == 2 ? draft.grade.film[0] : 0.0, value))),
          min: 0, max: 1, floor: 0, ceiling: 1, reset: 0, index: 201),
      ];
      case 6: return [
        choices(bands, band, (i) => band = i),
        const SizedBox(height: 12),
        grade(38+3*band, 'Hue', factor: 60, unit: '°'),
        grade(39+3*band, 'Saturation'), grade(40+3*band, 'Lightness'),
      ];
      case 7: return [
        grade(7,'Clarity'),grade(8,'Texture'),grade(9,'Sharpening'),
        grade(10,'Luminance noise reduction'),grade(11,'Color noise reduction'),
        const Divider(),
        SwitchListTile.adaptive(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Heal / clone spot'),
          subtitle: Text(healMode
              ? (healSource == null
                  ? 'Tap the source area on the photo, then tap the destination.'
                  : 'Source marked. Tap the destination to place the spot.')
              : 'Clone a source area onto a destination spot (single photos).'),
          value: healMode,
          onChanged: working ? null : (v) => redraw(() { healMode = v; healSource = null; }),
        ),
        if (healMode)
          slider('Heal radius', healRadius, (v) => redraw(() => healRadius = v),
            min: .002, max: .25, floor: .002, ceiling: .25, reset: .06, index: 400),
        if (draft.grade.healSpots.isNotEmpty) ...[
          Text('${draft.grade.healSpots.length} heal spot(s)'),
          TextButton(
            onPressed: working ? null : () {
              checkpoint();
              change(draft.copyWith(grade: draft.grade.withHealSpots(const [])));
            },
            child: const Text('Clear heal spots')),
        ],
      ];
      case 9: return [
        slider('Rotation', base.rotate, (a) { base.rotate = a; change(draft); },
          min: -180, max: 180, floor: -36000, ceiling: 36000, factor: 1, unit: '°'),
        slider('Lens distortion', base.lensDistortion, (a) { base.lensDistortion = a; change(draft); }),
        slider('Vertical keystone', base.perspectiveY, (a) { base.perspectiveY = a; change(draft); },
          min: -.45, max: .45, floor: -.45, ceiling: .45, reset: 0, index: 300),
        slider('Horizontal keystone', base.perspectiveX, (a) { base.perspectiveX = a; change(draft); },
          min: -.45, max: .45, floor: -.45, ceiling: .45, reset: 0, index: 301),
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
    if (image != null) imageCanvas(),
    if (working) const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator()),
    if (error != null) Center(child: ColoredBox(color: Colors.black87, child: TextButton(
      onPressed: () => schedule(now: true), child: Text('$error · Retry')))),
    Positioned(left: 8, top: 8, child: DecoratedBox(decoration: BoxDecoration(
      color: Colors.black54, borderRadius: BorderRadius.circular(4)),
      child: Padding(padding: const EdgeInsets.all(5),
        child: Text('${before ? "Before" : picking ? "Tap to sample" : panel==10 && renderedMode>=16 ? "Matte" : "Preview"}${channel == 0 ? "" : " · ${channels[channel]}"}',
          style: const TextStyle(color: Colors.white, fontSize: 12))))),
    Positioned(right: 4, bottom: 4, child: IconButton(
      tooltip: 'Fit image', color: Colors.white, icon: const Icon(Icons.fit_screen),
      onPressed: () => zoom.value = Matrix4.identity())),
  ]));

  Widget tools() => Column(children: [
    SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        for (final i in [0,10,2,5,6,1,3,4,7,8,if(widget.photo!=null)9])
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
            label: Text(panels[i],style:const TextStyle(fontSize:12)), selected: panel == i,
            showCheckmark: false, avatar:Icon(const [Icons.wb_sunny_outlined,Icons.tune,
              Icons.show_chart,Icons.layers_outlined,Icons.hdr_on,Icons.palette_outlined,
              Icons.colorize,Icons.details,Icons.auto_awesome,Icons.crop,Icons.gradient][i],size:16),
            onSelected: (_) {
              setState(() {
                final update = panel==10 || i==10 || channel!=0;
                panel = i; picker=0;
                if(i!=3)channel=0;
                if(update)schedule(now:true);
              });
              if (scroll.hasClients) scroll.jumpTo(0);
            })),
      ])),
    Expanded(child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(14,6,14,16),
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
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(
      textTheme: Theme.of(context).textTheme.copyWith(
        bodyMedium: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize:12),
        labelLarge: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize:12),
        bodySmall: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize:11)),
      sliderTheme: SliderTheme.of(context).copyWith(trackHeight:2,
        padding:const EdgeInsets.symmetric(horizontal:10,vertical:8),
        thumbShape:const RoundSliderThumbShape(enabledThumbRadius:6),
        overlayShape:const RoundSliderOverlayShape(overlayRadius:12))),
    child: PopScope<DevelopResult>(
    canPop: !dirty,
    onPopInvokedWithResult: (didPop, result) {
      if (!didPop && !finished) finish(current);
    },
    child: Scaffold(
    appBar: AppBar(title: Text(widget.title, overflow: TextOverflow.ellipsis), actions: [
      IconButton(tooltip: 'Presets', icon: const Icon(Icons.bookmarks_outlined), onPressed: openPresets),
      IconButton(tooltip: 'Virtual copies', icon: const Icon(Icons.file_copy_outlined),
        onPressed: widget.prefs == null ? null : openCopies),
      IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: undo.isEmpty ? null : () => history(undo, redo)),
      IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo), onPressed: redo.isEmpty ? null : () => history(redo, undo)),
      if (hasSource) IconButton(tooltip: 'Compare with saved', isSelected: before,
        icon: const Icon(Icons.compare), onPressed: () { setState(() {before = !before; picker=0;}); schedule(now: true); }),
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
        TextButton(onPressed: cancelEdit, child: const Text('Cancel')),
        if (hasSource) OutlinedButton(onPressed: working ? null : () =>
          finish(DevelopResult(draft, gain, export: true, base: base.copy())), child: const Text('Save & export')),
        FilledButton(onPressed: working ? null : () => finish(current), child: const Text('Apply')),
      ]))),
  )));
}
