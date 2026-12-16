import 'dart:io';
import 'package:flutter/material.dart';
import '../native/engine.dart';

class ResultViewer extends StatefulWidget {
  const ResultViewer({super.key, required this.path, required this.title});
  final String path, title;
  @override
  State<ResultViewer> createState() => _ResultViewerState();
}

class _ResultViewerState extends State<ResultViewer> {
  final transform = TransformationController();
  late File image = File(widget.path);
  double ev = 0, applied = 0;
  bool busy = false;
  String? error;
  Directory? temp;
  TapDownDetails? tap;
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
    if (!busy) cleanup();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: Text(widget.title), actions: [
      IconButton(tooltip: 'Fit to screen', icon: const Icon(Icons.fit_screen),
        onPressed: () => transform.value = Matrix4.identity()),
    ]),
    body: SafeArea(child: Column(children: [
      Expanded(child: LayoutBuilder(builder: (context, bounds) => GestureDetector(
        onDoubleTapDown: (details) => tap = details,
        onDoubleTap: () {
          if (transform.value.getMaxScaleOnAxis() > 1.01) {
            transform.value = Matrix4.identity();
          } else {
            final p = tap?.localPosition ?? Offset(bounds.maxWidth/2, bounds.maxHeight/2);
            transform.value = Matrix4.diagonal3Values(3, 3, 1)..setTranslationRaw(-2*p.dx, -2*p.dy, 0);
          }
        },
        child: InteractiveViewer(transformationController: transform, maxScale: 32,
          child: SizedBox(width: bounds.maxWidth, height: bounds.maxHeight,
            child: Image.file(image, fit: BoxFit.contain, gaplessPlayback: true,
              errorBuilder: (_, _, _) => const Center(child: Text('Cannot decode image.'))))),
      ))),
      if (busy) const LinearProgressIndicator(),
      if (error != null) Padding(padding: const EdgeInsets.all(8), child: Text(error!)),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: Column(children: [
        Row(children: [Text('Exposure ${ev >= 0 ? '+' : ''}${ev.toStringAsFixed(1)} EV'), const Spacer(),
          TextButton(onPressed: busy ? null : () { setState(() => ev = 0); adjust(0); }, child: const Text('Reset'))]),
        Slider(value: ev, min: -6, max: 6, divisions: 48,
          label: '${ev.toStringAsFixed(2)} EV',
          onChanged: busy ? null : (v) => setState(() => ev = v),
          onChangeEnd: busy ? null : adjust),
        const Text('View only · original HDR and exports unchanged'),
      ])),
    ])),
  );
}
