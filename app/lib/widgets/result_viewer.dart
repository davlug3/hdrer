import 'dart:io';
import 'package:flutter/material.dart';
import '../native/engine.dart';
import 'full_photo_preview.dart';

class ResultViewer extends StatefulWidget {
  const ResultViewer({super.key, required this.path, required this.title, this.originals = const [], this.previousPath,
    this.canTune = false, this.initialCompare = false});
  final String path, title;
  final List<String> originals;
  final String? previousPath;
  final bool canTune, initialCompare;
  @override
  State<ResultViewer> createState() => _ResultViewerState();
}

class _ResultViewerState extends State<ResultViewer> {
  final transform = TransformationController();
  final otherTransform = TransformationController();
  bool comparing = false, syncing = false;
  int selected = 0;
  bool get hasPrevious => widget.previousPath != null &&
      widget.previousPath != widget.path && File(widget.previousPath!).existsSync();
  bool get canCompare => widget.originals.isNotEmpty || hasPrevious;

  @override
  void initState() {
    super.initState();
    comparing = widget.initialCompare && canCompare;
    if (hasPrevious) {
      selected = -1;
    } else {
      // The reference has the closest framing to the merged bracket.
      try {
        final fields = File('${File(widget.path).parent.parent.path}/register/size.txt')
            .readAsStringSync().trim().split(RegExp(r'\s+'));
        final index = int.parse(fields[2]);
        if (index >= 0 && index < widget.originals.length) selected = index;
      } catch (_) {}
    }
    transform.addListener(() => sync(transform, otherTransform));
    otherTransform.addListener(() => sync(otherTransform, transform));
  }

  void sync(TransformationController from, TransformationController to) {
    if (syncing || !comparing) return;
    syncing = true;
    try { to.value = Matrix4.copy(from.value); }
    finally { syncing = false; }
  }

  void fit() {
    transform.value = Matrix4.identity();
    otherTransform.value = Matrix4.identity();
  }

  void toggleCompare() {
    fit();
    setState(() => comparing = !comparing);
  }

  late File image = File(widget.path);
  double ev = 0, applied = 0;
  bool busy = false;
  String? error;
  Directory? temp;
  Future<void> adjust(double value) async {
    if (busy) return;
    setState(() { busy = true; error = null; });
    try {
      if (value == 0) {
        if (mounted) setState(() { image = File(widget.path); applied = 0; });
      } else {
        temp ??= await Directory.systemTemp.createTemp('hdrer-view-');
        final next = File('${temp!.path}/${DateTime.now().microsecondsSinceEpoch}.png');
        await Engine.viewExposure(File(widget.path).parent.parent.path, next.path, value);
        if (mounted) {
          final old = image;
          setState(() { image = next; applied = value; });
          if (old.path != widget.path) { await FileImage(old).evict(); await old.delete(); }
        }
      }
    } catch (e) {
      if (mounted) setState(() { error = '$e'; ev = applied; });
    } finally {
      if (mounted) setState(() => busy = false);
      else await cleanup();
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
    if (!busy) cleanup();
    super.dispose();
  }
  Widget pane(TransformationController controller, Widget child) =>
    LayoutBuilder(builder: (context, bounds) {
      Offset? tap;
      return GestureDetector(
        onDoubleTapDown: (details) => tap = details.localPosition,
        onDoubleTap: () {
          if (controller.value.getMaxScaleOnAxis() > 1.01) {
            controller.value = Matrix4.identity();
          } else {
            final p = tap ?? Offset(bounds.maxWidth / 2, bounds.maxHeight / 2);
            controller.value = Matrix4.diagonal3Values(3, 3, 1)
              ..setTranslationRaw(-2 * p.dx, -2 * p.dy, 0);
          }
        },
        child: InteractiveViewer(transformationController: controller, maxScale: 32,
          child: SizedBox(width: bounds.maxWidth, height: bounds.maxHeight, child: child)),
      );
    });

  Widget resultImage() => Image.file(image, fit: BoxFit.contain, gaplessPlayback: true,
    errorBuilder: (_, _, _) => const Center(child: Text('Cannot decode image.')));

  Widget comparison() => Column(children: [
    Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
      const Text('Compare with'),
      const SizedBox(width: 8),
      Expanded(child: DropdownButton<int>(
        isExpanded: true, value: selected,
        items: [
          if (hasPrevious) const DropdownMenuItem(value: -1, child: Text('Previous merge')),
          for (var i = 0; i < widget.originals.length; i++)
            DropdownMenuItem(value: i, child: Text('${i + 1} · ${File(widget.originals[i]).uri.pathSegments.last}',
              maxLines: 1, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (value) { if (value != null) { fit(); setState(() => selected = value); } },
      )),
    ])),
    Expanded(child: Row(children: [
      Expanded(child: Column(children: [
        Text(selected == -1 ? 'Previous' : 'Original ${selected + 1}'),
        Expanded(child: pane(otherTransform,
          FullPhotoPreview(key: ValueKey(selected), path: selected == -1
              ? widget.previousPath! : widget.originals[selected], interactive: false))),
      ])),
      const VerticalDivider(width: 1),
      Expanded(child: Column(children: [
        const Text('Current merge'),
        Expanded(child: pane(transform, resultImage())),
      ])),
    ])),
    const Padding(padding: EdgeInsets.all(4), child: Text('Linked zoom and pan · framing may differ',
      textAlign: TextAlign.center, style: TextStyle(fontSize: 12))),
  ]);

  Widget controls() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      if (busy) const LinearProgressIndicator(),
      if (error != null) Text(error!),
      Row(children: [
        Expanded(child: Text('View exposure ${ev >= 0 ? '+' : ''}${ev.toStringAsFixed(1)} EV')),
        TextButton(onPressed: busy ? null : () { setState(() => ev = 0); adjust(0); },
          child: const Text('Reset')),
      ]),
      Slider(value: ev, min: -6, max: 6, divisions: 48,
        label: '${ev.toStringAsFixed(2)} EV',
        onChanged: busy ? null : (v) => setState(() => ev = v),
        onChangeEnd: busy ? null : adjust),
      const Text('View only · original HDR and exports unchanged', textAlign: TextAlign.center),
    ]),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: Text(widget.title), actions: [
      if (widget.canTune) IconButton(tooltip: 'HDR processing settings',
        icon: const Icon(Icons.tune), onPressed: busy ? null : () => Navigator.pop(context, true)),
      if (canCompare) IconButton(tooltip: comparing ? 'Single result' : 'Side-by-side comparison',
        icon: Icon(comparing ? Icons.photo_outlined : Icons.compare), onPressed: toggleCompare),
      IconButton(tooltip: 'Fit to screen', icon: const Icon(Icons.fit_screen), onPressed: fit),
    ]),
    body: SafeArea(child: LayoutBuilder(builder: (_, bounds) {
      final view = comparing ? comparison() : pane(transform, resultImage());
      if (bounds.maxWidth >= 650 && bounds.maxHeight < 480) {
        return Row(children: [
          Expanded(child: view),
          SizedBox(width: 280, child: SingleChildScrollView(child: controls())),
        ]);
      }
      return Column(children: [
        Expanded(child: view),
        ConstrainedBox(constraints: BoxConstraints(maxHeight: bounds.maxHeight * .45),
          child: SingleChildScrollView(child: controls())),
      ]);
    })),
  );
}
