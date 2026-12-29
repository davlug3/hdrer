import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../native/engine.dart';
import '../raw_formats.dart';
import '../studio_workflow_models.dart';

typedef RawThumbnailLoader = Future<Uint8List?> Function(String path);

/// Keep only small, app-owned RAW derivatives in memory. Decode at most one
/// RAW at a time and allow render tasks to suspend the queue.
class RawThumbnailCache {
  RawThumbnailCache({RawThumbnailLoader? loader}) : _loader = loader ?? _loadRaw;
  final RawThumbnailLoader _loader;
  final _entries = <String, Future<Uint8List?>>{};
  Future<void> _tail = Future<void>.value();
  Future<void>? _active;
  Completer<void>? _gate;
  bool _closed = false;
  int _pauseCount = 0;

  static Future<Uint8List?> _loadRaw(String path) async {
    final folder = await Directory.systemTemp.createTemp('hdrer-angle-thumb-');
    try {
      final output = File('${folder.path}/preview.hdrer-thumb.jpg');
      await Engine.rawThumbnail(path, output.path);
      return await output.readAsBytes();
    } finally {
      try { await folder.delete(recursive: true); } on FileSystemException { /* Cache only. */ }
    }
  }

  Future<Uint8List?> get(String path) {
    if (_closed) return Future<Uint8List?>.value(null);
    final cached = _entries.remove(path);
    if (cached != null) {
      _entries[path] = cached;
      return cached;
    }
    final result = Completer<Uint8List?>();
    final future = result.future;
    _entries[path] = future;
    if (_entries.length > 64) _entries.remove(_entries.keys.first);
    _tail = _tail.then((_) async {
      while (_gate != null && !_closed) { await _gate!.future; }
      if (_closed || !identical(_entries[path], future)) {
        result.complete(null);
        return;
      }
      final work = Future<Uint8List?>.sync(() => _loader(path));
      _active = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
      try { result.complete(await work); }
      catch (_) { result.complete(null); }
      finally { _active = null; }
    });
    return future;
  }

  /// Wait only for the in-flight decode, never the queued thumbnails.
  Future<void> pause() {
    if (_closed) return Future<void>.value();
    _pauseCount++;
    _gate ??= Completer<void>();
    return _active ?? Future<void>.value();
  }

  void resume() {
    if (_pauseCount > 0) _pauseCount--;
    if (_pauseCount != 0) return;
    final gate = _gate;
    _gate = null;
    gate?.complete();
  }

  void clear() => _entries.clear();

  void dispose() {
    _closed = true;
    clear();
    _pauseCount = 0;
    resume();
  }
}

/// All original frames in an angle, in merge order. Wrap instead of hiding
/// frames off-screen, and use the existing full-size viewer on tap.
class AnglePhotoGrid extends StatelessWidget {
  const AnglePhotoGrid({
    super.key,
    required this.photos,
    required this.cache,
    required this.onPhoto,
  });
  final List<ImportedPhotoItem> photos;
  final RawThumbnailCache cache;
  final ValueChanged<ImportedPhotoItem>? onPhoto;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 6.0;
      final columns = ((constraints.maxWidth + gap) / 76).floor().clamp(1, 8);
      final width = ((constraints.maxWidth - gap * (columns - 1)) / columns).clamp(48.0, 104.0).toDouble();
      return Wrap(
        spacing: gap,
        runSpacing: 8,
        children: [
          for (final photo in photos)
            SizedBox(
              key: ValueKey(photo.path),
              width: width,
              child: Tooltip(
                message: '${photo.fileName} · ${photo.exposureLabel}',
                child: InkWell(
                  onTap: onPhoto == null ? null : () => onPhoto!(photo),
                  borderRadius: BorderRadius.circular(6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AspectRatio(
                        aspectRatio: 1.12,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: ColoredBox(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            child: _image(photo),
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(photo.exposureLabel == 'From metadata' || photo.exposureLabel.isEmpty
                        ? photo.fileName : photo.exposureLabel,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelSmall),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _image(ImportedPhotoItem photo) {
    const unavailable = Center(child: Icon(Icons.broken_image_outlined, size: 22));
    if (!supportedRawName(photo.path)) {
      return Image.file(File(photo.path), fit: BoxFit.contain,
        cacheWidth: 320, errorBuilder: (_, _, _) => unavailable);
    }
    return FutureBuilder<Uint8List?>(
      future: cache.get(photo.path),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: SizedBox.square(dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final bytes = snapshot.data;
        if (bytes == null) return unavailable;
        return Image.memory(bytes, fit: BoxFit.contain,
          cacheWidth: 320, errorBuilder: (_, _, _) => unavailable);
      },
    );
  }
}
