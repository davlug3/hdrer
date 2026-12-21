import 'dart:io';
import 'package:flutter/material.dart';
import 'global_status.dart';
import '../native/engine.dart';
import '../raw_formats.dart';

// Decode once per view, off the UI isolate. Remove the app-owned derivative
// when the screen closes, even when the user leaves during decoding.
class FullPhotoPreview extends StatefulWidget {
  const FullPhotoPreview({super.key, required this.path, this.colorMatrix, this.interactive = true});
  final String path;
  final List<double>? colorMatrix;
  final bool interactive;

  @override
  State<FullPhotoPreview> createState() => _FullPhotoPreviewState();
}

class _FullPhotoPreviewState extends State<FullPhotoPreview> {
  late final Future<File> _image;
  Directory? _temp;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _image = _decode();
  }

  Future<File> _decode() async {
    if (!supportedRawName(widget.path)) return File(widget.path);
    final activity = GlobalActivity.begin('Developing RAW preview');
    try {
      final temp = await Directory.systemTemp.createTemp('hdrer-raw-preview-');
      _temp = temp;
      final file = File('${temp.path}/preview.png');
      await Engine.rawPreview(widget.path, file.path);
      return file;
    } finally {
      activity.close();
      final temp = _temp;
      if (_closed && temp != null && await temp.exists()) await temp.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    _closed = true;
    _image.then<void>((_) async {
      final dir = _temp;
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    }, onError: (Object _) async {
      final dir = _temp;
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    }).catchError((Object _) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<File>(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.hasError) return Center(child: Text(snapshot.error.toString()));
      if (!snapshot.hasData) {
        return const Center(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [CircularProgressIndicator(), SizedBox(height: 12),
          Text('Developing full-resolution RAW…')],
      ));
      }
      Widget image = Image.file(snapshot.data!, fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const Center(child: Text('Cannot decode preview.')));
      if (widget.colorMatrix != null) {
        image = ColorFiltered(colorFilter: ColorFilter.matrix(widget.colorMatrix!), child: image);
      }
      return widget.interactive ? InteractiveViewer(maxScale: 16, child: image) : image;
    },
  );
}
