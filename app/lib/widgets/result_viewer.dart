import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'resettable_slider.dart';
import 'edit_controls.dart';
import '../display_settings.dart';
import '../development_settings.dart';
import '../native/engine.dart';
import 'full_photo_preview.dart';
import 'global_status.dart';
import 'gpu_proof.dart';
import '../diagnostic_log.dart';

typedef DisplayRenderer =
    Future<DisplayStats> Function(
      String root,
      String dest,
      double ev,
      ToneOperator tone,
      int channel,
      int overlay,
      String? lut,
    );

class ResultViewer extends StatefulWidget {
  const ResultViewer({
    super.key,
    required this.path,
    required this.title,
    this.originals = const [],
    this.intermediates = const [],
    this.previousPath,
    this.canTune = false,
    this.initialCompare = false,
    this.renderer = Engine.viewDisplay,
  });
  final String path, title;
  final List<String> originals, intermediates;
  final String? previousPath;
  final bool canTune, initialCompare;
  final DisplayRenderer renderer;
  @override
  State<ResultViewer> createState() => _ResultViewerState();
}

class _ResultViewerState extends State<ResultViewer> {
  final transform = TransformationController();
  final otherTransform = TransformationController();
  int compare = 0, selected = 0, channel = 0, overlay = 0;
  bool syncing = false, busy = false, histogram = false, inspect = false;
  double ev = 0, divider = .5;
  ToneOperator tone = ToneOperator.reinhard;
  ToneOperator savedTone = ToneOperator.reinhard;
  String? lut, error, pixel;
  DisplayStats? stats;
  Size viewport = Size.zero;
  Directory? temp;
  static const proofEdge = 1536;
  bool fullDetail = false, proofReduced = false;
  bool liveShader = true, shaderLoading = false, shaderUnavailable = false, draggingEv = false, showDraft = false;
  GpuProof? gpuProof;
  Future<void>? shaderPending;
  bool hasSavedGrade = false;
  bool get shaderEligible => !hasSavedGrade && (Platform.isAndroid || Platform.isIOS) && widget.renderer == Engine.viewDisplay &&
      !fullDetail && channel == 0 && overlay == 0 && lut == null && supportsShaderTone(tone, hdr: hdr);
  bool get canShowDraft => liveShader && shaderEligible && gpuProof != null && showDraft;
  (double, ToneOperator, int, int, String?, bool)? lastProofKey;
  late File image = initialImage();

  File initialImage() {
    final thumb = File('${File(widget.path).parent.path}/thumbnail.png');
    return File(widget.path).uri.pathSegments.last == 'preview.png' && thumb.existsSync()
      ? thumb : File(widget.path);
  }
  String get root => File(widget.path).parent.parent.path;
  bool get hdr => File('$root/master/panorama.hdr').existsSync();
  bool get hasPrevious =>
      widget.previousPath != null &&
      widget.previousPath != widget.path &&
      File(widget.previousPath!).existsSync();
  List<String> get references => [...widget.originals, ...widget.intermediates];
  bool get canCompare => references.isNotEmpty || hasPrevious;
  String get reference =>
      selected == -1 ? widget.previousPath! : references[selected];
  String referenceLabel(int i) => i < 0
      ? 'Previous'
      : i < widget.originals.length
      ? 'Original ${i + 1}'
      : 'Intermediate ${i - widget.originals.length + 1}';

  @override
  void initState() {
    super.initState();
    try {
      final recipe = DevelopmentSettings.read(root);
      savedTone = recipe?.tone ?? ToneOperator.reinhard;
      hasSavedGrade = recipe != null && (recipe.grade.active || recipe.contrast != 0 ||
          recipe.highlights != 0 || recipe.shadows != 0 || recipe.blacks != 0 || recipe.whites != 0);
    }
    catch (_) { /* Native render reports an invalid recipe. */ }
    tone = savedTone;
    compare = widget.initialCompare && canCompare ? 1 : 0;
    if (hasPrevious) {
      selected = -1;
    } else {
      try {
        final fields = File(
          '$root/register/size.txt',
        ).readAsStringSync().trim().split(RegExp(r'\s+'));
        final index = int.parse(fields[2]);
        if (index >= 0 && index < widget.originals.length) selected = index;
      } catch (_) {}
    }
    transform.addListener(() => sync(transform, otherTransform));
    otherTransform.addListener(() => sync(otherTransform, transform));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          (File('$root/merge/hdr.f32').existsSync() ||
              widget.renderer != Engine.viewDisplay)) {
        refresh();
      }
    });
  }

  void sync(TransformationController from, TransformationController to) {
    if (syncing || compare == 0) return;
    syncing = true;
    try {
      to.value = Matrix4.copy(from.value);
    } finally {
      syncing = false;
    }
  }

  void fit() {
    transform.value = Matrix4.identity();
    otherTransform.value = Matrix4.identity();
  }

  Rect fitted(Size bounds) {
    final s = stats;
    if (s == null || bounds.isEmpty) return Offset.zero & bounds;
    final ratio = math.min(bounds.width / s.width, bounds.height / s.height);
    return Rect.fromCenter(
      center: bounds.center(Offset.zero),
      width: s.width * ratio,
      height: s.height * ratio,
    );
  }

  Future<void> actualPixels() async {
    if (busy) return;
    if (proofReduced) {
      setState(() => fullDetail = true);
      await refresh();
      if (!mounted || proofReduced) return;
    }
    final s = stats;
    if (s == null || viewport.isEmpty) return;
    final r = fitted(viewport);
    final scale = s.width / (r.width * MediaQuery.devicePixelRatioOf(context));
    // One source pixel per physical screen pixel, centered in the viewport.
    final center = viewport.center(Offset.zero);
    transform.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(center.dx * (1 - scale), center.dy * (1 - scale), 0);
  }

  Future<void> prepareShader() async {
    if (!liveShader || !shaderEligible || shaderLoading || shaderUnavailable || gpuProof != null) return;
    setState(() => shaderLoading = true);
    try {
      final proof = await GpuProof.load(root);
      if (!mounted) { proof.dispose(); return; }
      setState(() {
        gpuProof = proof;
        if (draggingEv && liveShader && shaderEligible) showDraft = true;
      });
    } catch (e) {
      DiagnosticLog.event('preview', 'Live shader unavailable: $e');
      if (mounted) setState(() => shaderUnavailable = true);
    } finally {
      if (mounted) setState(() => shaderLoading = false);
    }
  }

  void startEv(double _) {
    draggingEv = true;
    if (liveShader && shaderEligible && shaderPending == null) shaderPending = prepareShader();
  }

  void changeEv(double value) {
    setState(() {
      ev = value;
      if (draggingEv && liveShader && shaderEligible && gpuProof != null) showDraft = true;
    });
  }

  Future<void> endEv(double _) async {
    draggingEv = false;
    await refresh();
    if (mounted && showDraft) setState(() => showDraft = false);
  }

  Future<void> refresh() async {
    if (busy) return;
    final key = (ev, tone, channel, overlay, lut, fullDetail);
    if (key == lastProofKey && image.existsSync()) return;
    setState(() {
      busy = true;
      error = null;
      pixel = null;
    });
    final activity = GlobalActivity.begin(fullDetail ? 'Rendering full-resolution proof' : 'Rendering inspection preview');
    File? next;
    try {
      // GPU source generation holds the same native project lock as proofs.
      await shaderPending;
      if (!mounted) return;
      temp ??= await Directory.systemTemp.createTemp('hdrer-view-');
      next = File(
        '${temp!.path}/proof-${DateTime.now().microsecondsSinceEpoch}.png',
      );
      final reduced = !fullDetail && widget.renderer == Engine.viewDisplay;
      final report = reduced
        ? await Engine.viewDisplayProxy(root, next.path, ev, tone, channel, overlay, lut, maxEdge: proofEdge)
        : await widget.renderer(root, next.path, ev, tone, channel, overlay, lut);
      if (mounted) {
        final old = image;
        setState(() {
          image = next!;
          stats = report;
          proofReduced = reduced && math.max(report.width, report.height) > proofEdge;
          lastProofKey = key;
          showDraft = false;
        });
        if (temp != null && old.path.startsWith('${temp!.path}/')) {
          await FileImage(old).evict();
          if (await old.exists()) await old.delete();
        }
      }
    } catch (e) {
      if (next != null && await next.exists()) await next.delete();
      if (mounted) {
        setState(() {
          error = '$e — last successful image shown';
          showDraft = false;
        });
      }
    } finally {
      activity.close();
      if (mounted) {
        setState(() => busy = false);
      } else {
        await cleanup();
      }
    }
  }

  Future<void> cleanup() async {
    final dir = temp;
    if (dir != null && await dir.exists()) await dir.delete(recursive: true);
  }

  @override
  void dispose() {
    transform.dispose();
    otherTransform.dispose();
    gpuProof?.dispose();
    if (!busy) cleanup();
    super.dispose();
  }

  Future<void> pickLut() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = picked?.files.single.path;
    if (!mounted || path == null) return;
    if (!path.toLowerCase().endsWith('.cube')) {
      setState(() => error = 'Select a 3D .cube LUT (2–64 points per axis).');
      return;
    }
    lastProofKey = null;
    setState(() => lut = path);
    await refresh();
  }

  Future<void> sample(Offset p, Size size) async {
    final s = stats;
    if (!inspect || s == null || busy || canShowDraft) return;
    final box = fitted(size);
    if (!box.contains(p) || (compare == 2 && p.dx < size.width * divider)) {
      return;
    }
    final x = ((p.dx - box.left) * s.width / box.width).floor().clamp(
      0,
      s.width - 1,
    );
    final y = ((p.dy - box.top) * s.height / box.height).floor().clamp(
      0,
      s.height - 1,
    );
    try {
      final rgb = await Engine.inspectPixel(root, x, y);
      if (mounted) {
        setState(
          () => pixel = rgb == null
              ? '($x, $y) · no coverage'
              : '($x, $y) · Linear R ${rgb[0].toStringAsPrecision(5)} G ${rgb[1].toStringAsPrecision(5)} B ${rgb[2].toStringAsPrecision(5)}',
        );
      }
    } catch (e) {
      if (mounted) setState(() => pixel = '$e');
    }
  }

  int get sourceCount {
    try {
      final fields = File(
        '$root/project.txt',
      ).readAsStringSync().trim().split(RegExp(r'\s+'));
      final count = int.parse(fields[1]);
      return count >= 2 && count <= 64 ? count : 0;
    } catch (_) {
      return 0;
    }
  }

  void sourceMetadata() {
    final count = sourceCount;
    if (count == 0) return;
    var index = 0;
    var pending = Engine.sourceMetadata(root, index);
    showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          title: const Text('Project source metadata'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButton<int>(
                  value: index,
                  isExpanded: true,
                  items: [
                    for (var i = 0; i < count; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text('Project input ${i + 1}'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setLocal(() {
                        index = v;
                        pending = Engine.sourceMetadata(root, index);
                      });
                    }
                  },
                ),
                Flexible(
                  child: FutureBuilder<Map<String, String>>(
                    future: pending,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Text(snapshot.error.toString());
                      }
                      return SingleChildScrollView(
                        child: SelectableText(
                          snapshot.data!.entries
                              .map((e) => '${e.key}: ${e.value}')
                              .join('\n'),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  void metadata() {
    final s = stats;
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Result metadata'),
        content: SingleChildScrollView(
          child: SelectableText(
            [
              widget.title,
              widget.path,
              if (s != null)
                'Dimensions: ${s.width} × ${s.height}',
              'Source: ${hdr ? 'scene-linear HDR radiance' : 'linear SDR/composite'}',
              'Working primaries: Rec.709 / sRGB · float32 BGR',
              proofReduced ? 'Preview: sampled sRGB SDR proof · 8-bit' : 'Preview: full-size sRGB SDR proof · 8-bit',
              'Operator: ${tone.label}',
              'View EV: ${ev.toStringAsFixed(2)}',
              if (lut != null)
                'Display LUT: ${File(lut!).uri.pathSegments.last}',
              if (s != null) '${proofReduced ? 'Covered proof samples' : 'Covered pixels'}: ${s.covered}',
              if (canCompare && compare != 0) 'Reference: $reference',
              if (widget.originals.isNotEmpty)
                'Original frames: ${widget.originals.length}',
            ].join('\n\n'),
          ),
        ),
        actions: [
          if (sourceCount > 0)
            TextButton(
              onPressed: sourceMetadata,
              child: const Text('Source metadata'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget pane(
    TransformationController controller,
    Widget child, {
    bool current = false,
  }) => LayoutBuilder(
    builder: (context, bounds) {
      final size = Size(bounds.maxWidth, bounds.maxHeight);
      if (current) viewport = size;
      Offset? tap;
      return GestureDetector(
        onDoubleTapDown: (d) => tap = d.localPosition,
        onDoubleTap: () {
          if (controller.value.getMaxScaleOnAxis() > 1.01) {
            controller.value = Matrix4.identity();
          } else {
            final p = tap ?? size.center(Offset.zero);
            controller.value = Matrix4.diagonal3Values(3, 3, 1)
              ..setTranslationRaw(-2 * p.dx, -2 * p.dy, 0);
          }
        },
        child: InteractiveViewer(
          transformationController: controller,
          maxScale: 512,
          minScale: .1,
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: current && inspect
                  ? (d) => sample(d.localPosition, size)
                  : null,
              child: child,
            ),
          ),
        ),
      );
    },
  );
  Widget resultImage() => canShowDraft ? CustomPaint(painter: GpuProofPainter(gpuProof!, ev, tone), size: Size.infinite) : Image.file(
    image,
    fit: BoxFit.contain,
    gaplessPlayback: true,
    errorBuilder: (_, _, _) =>
        const Center(child: Text('Cannot decode image.')),
  );
  Widget referenceImage() => FullPhotoPreview(
    key: ValueKey(reference),
    path: reference,
    interactive: false,
  );
  Widget comparison() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            const Text('Compare with'),
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButton<int>(
                isExpanded: true,
                value: selected,
                items: [
                  if (hasPrevious)
                    const DropdownMenuItem(
                      value: -1,
                      child: Text('Previous result'),
                    ),
                  for (var i = 0; i < references.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        '${referenceLabel(i)} · ${File(references[i]).uri.pathSegments.last}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    fit();
                    setState(() => selected = value);
                  }
                },
              ),
            ),
          ],
        ),
      ),
      if (compare == 1)
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    Text(referenceLabel(selected)),
                    Expanded(child: pane(otherTransform, referenceImage())),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    const Text('Current result'),
                    Expanded(
                      child: pane(transform, resultImage(), current: true),
                    ),
                  ],
                ),
              ),
            ],
          ),
        )
      else ...[
        Expanded(
          child: pane(
            transform,
            Stack(
              fit: StackFit.expand,
              children: [
                resultImage(),
                ClipRect(clipper: _SplitClip(divider), child: referenceImage()),
                Align(
                  alignment: Alignment(divider * 2 - 1, 0),
                  child: Container(width: 2, color: Colors.white),
                ),
              ],
            ),
            current: true,
          ),
        ),
        TextButton(onPressed: () async {
          final v = await enterValue(context, 'Split position', divider, 0, 1, reset: .5, factor: 100, unit: '%');
          if (mounted && v != null) setState(() => divider = v);
        }, child: Text('Split ${numberText(divider*100)}%')),
        ResettableSlider(
          defaultValue: .5,
          value: divider,
          onChanged: (v) => setState(() => divider = v),
          label: 'Split position',
        ),
      ],
      const Text(
        'Linked zoom/pan · framing may differ',
        style: TextStyle(fontSize: 12),
      ),
    ],
  );
  Widget controls() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (pixel != null) SelectableText(pixel!),
        Text(
          hdr ? 'HDR source · sRGB SDR proof' : 'Linear source · sRGB proof',
        ),
        Row(children: [
          Expanded(child: Text(canShowDraft ? 'Live shader draft · native proof on release' : proofReduced ? 'Fast sampled preview · approximate histogram' : (stats == null ? 'Preparing proof…' : 'Full-resolution proof'))),
          TextButton(onPressed: busy ? null : () {
            setState(() => fullDetail = !fullDetail);
            refresh();
          }, child: Text(fullDetail ? 'Fast preview' : 'Full detail')),
        ]),
        Row(
          children: [
            Expanded(child: TextButton(onPressed: busy ? null : () async {
              final v = await enterValue(context, 'Preview offset', ev, -8, 8, unit: ' EV');
              if (mounted && v != null) { changeEv(v); await endEv(v); }
            }, child: Text('Preview offset ${numberText(ev)} EV'))),
            TextButton(
              onPressed: busy
                  ? null
                  : () {
                      setState(() {
                        ev = 0;
                        tone = savedTone;
                        channel = 0;
                        overlay = 0;
                        lut = null;
                      });
                      refresh();
                    },
              child: const Text('Reset'),
            ),
          ],
        ),
        ResettableSlider(
          defaultValue: 0,
          value: ev,
          min: math.min(-6.0, ev),
          max: math.max(6.0, ev),
          label: '${ev.toStringAsFixed(2)} EV',
          onChangeStart: busy ? null : startEv,
          onChanged: busy ? null : changeEv,
          onChangeEnd: busy ? null : endEv,
        ),
        if (shaderEligible && !shaderUnavailable)
          Row(children: [
            Expanded(child: Text(shaderLoading ? 'Preparing live shader…' : 'Live shader preview')),
            Switch(value: liveShader, onChanged: busy ? null : (value) => setState(() { liveShader = value; showDraft = false; })),
          ]),
        if (shaderUnavailable) const Text('Live shader unavailable · native proof on release.'),
        if (hdr)
          Row(
            children: [
              const Text('Tone'),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<ToneOperator>(
                  isExpanded: true,
                  value: tone,
                  items: [
                    for (final t in ToneOperator.values)
                      DropdownMenuItem(value: t, child: Text(t.label)),
                  ],
                  onChanged: busy
                      ? null
                      : (v) {
                          if (v != null) {
                            setState(() => tone = v);
                            refresh();
                          }
                        },
                ),
              ),
            ],
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<int>(
              value: channel,
              items: [
                for (var i = 0; i < 4; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text(['RGB', 'Red', 'Green', 'Blue'][i]),
                  ),
              ],
              onChanged: busy
                  ? null
                  : (v) {
                      if (v != null) {
                        setState(() => channel = v);
                        refresh();
                      }
                    },
            ),
            DropdownButton<int>(
              value: overlay,
              items: [
                for (var i = 0; i < 3; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text(['No overlay', 'Clipping', 'Focus peaking'][i]),
                  ),
              ],
              onChanged: busy
                  ? null
                  : (v) {
                      if (v != null) {
                        setState(() => overlay = v);
                        refresh();
                      }
                    },
            ),
            FilterChip(
              label: const Text('Histogram'),
              selected: histogram,
              onSelected: (v) => setState(() => histogram = v),
            ),
            FilterChip(
              label: const Text('Inspect pixel'),
              selected: inspect,
              onSelected: (v) => setState(() => inspect = v),
            ),
            TextButton.icon(
              onPressed: busy ? null : pickLut,
              icon: const Icon(Icons.upload_file),
              label: Text(
                lut == null ? 'LUT' : File(lut!).uri.pathSegments.last,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (lut != null)
              IconButton(
                tooltip: 'Remove LUT',
                onPressed: busy
                    ? null
                    : () {
                        setState(() => lut = null);
                        refresh();
                      },
                icon: const Icon(Icons.clear),
              ),
          ],
        ),
        if (overlay == 1) const Text('Red: highlight clipping · blue: shadows'),
        if (overlay == 2)
          const Text('Green: strong local luminance edges (focus aid)'),
        if (inspect)
          const Text('Tap the current result to read source-linear RGB.'),
        if (histogram && stats != null && !canShowDraft) ...[
          SizedBox(
            height: 68,
            width: double.infinity,
            child: CustomPaint(painter: _Histogram(stats!.histogram)),
          ),
          Text(
            '${proofReduced ? 'Sampled luminance · highlights ' : 'Display luminance · highlights '}${stats!.highlights} · shadows ${stats!.shadows}',
          ),
        ],
      ],
    ),
  );
  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(useMaterial3: true),
    child: Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.canTune)
            IconButton(
              tooltip: 'Develop saved image',
              icon: const Icon(Icons.tune),
              onPressed: busy ? null : () => Navigator.pop(context, true),
            ),
          if (canCompare)
            PopupMenuButton<int>(
              tooltip: 'Comparison mode',
              icon: const Icon(Icons.compare),
              initialValue: compare,
              onSelected: (v) {
                fit();
                setState(() => compare = v);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 0, child: Text('Single result')),
                PopupMenuItem(value: 1, child: Text('Side by side')),
                PopupMenuItem(value: 2, child: Text('Split view')),
              ],
            ),
          IconButton(
            tooltip: 'Metadata',
            icon: const Icon(Icons.info_outline),
            onPressed: metadata,
          ),
          IconButton(
            tooltip: 'Actual pixels (1:1)',
            icon: const Icon(Icons.filter_1),
            onPressed: stats == null || busy ? null : actualPixels,
          ),
          IconButton(
            tooltip: 'Fit to screen',
            icon: const Icon(Icons.fit_screen),
            onPressed: fit,
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (_, bounds) {
            final view = compare != 0
                ? comparison()
                : pane(transform, resultImage(), current: true);
            if (bounds.maxWidth >= 650 && bounds.maxHeight < 480) {
              return Row(
                children: [
                  Expanded(child: view),
                  SizedBox(
                    width: 300,
                    child: SingleChildScrollView(child: controls()),
                  ),
                ],
              );
            }
            return Column(
              children: [
                Expanded(child: view),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: bounds.maxHeight * .45,
                  ),
                  child: SingleChildScrollView(child: controls()),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _SplitClip extends CustomClipper<Rect> {
  const _SplitClip(this.fraction);
  final double fraction;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);
  @override
  bool shouldReclip(_SplitClip oldClip) => oldClip.fraction != fraction;
}

class _Histogram extends CustomPainter {
  const _Histogram(this.bins);
  final List<int> bins;
  @override
  void paint(Canvas canvas, Size size) {
    final peak = bins.fold<int>(1, math.max);
    final path = Path()..moveTo(0, size.height);
    for (var i = 0; i < bins.length; i++) {
      path.lineTo(
        i * size.width / (bins.length - 1),
        size.height * (1 - bins[i] / peak),
      );
    }
    path.lineTo(size.width, size.height);
    path.close();
    canvas.drawPath(path, Paint()..color = Colors.white70);
  }

  @override
  bool shouldRepaint(_Histogram oldDelegate) => oldDelegate.bins != bins;
}
