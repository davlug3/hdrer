import 'dart:io';
import 'package:flutter/material.dart';
import '../raw_formats.dart';
import '../studio_workflow_models.dart';

class PhotoViewScreen extends StatelessWidget {
  const PhotoViewScreen({super.key, required this.photo});
  final ImportedPhotoItem photo;

  @override
  Widget build(BuildContext context) {
    final file = File(photo.path);
    final isBitmap = !supportedRawName(photo.path) && file.existsSync();
    return Scaffold(
      appBar: AppBar(title: Text(photo.fileName)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Angle: ${photo.angleLabel}'),
                Text('Exposure: ${photo.exposureLabel}'),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: isBitmap
                  ? InteractiveViewer(
                      child: Image.file(
                        file,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Text('Cannot decode image preview.'),
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.raw_on_outlined, size: 48),
                        const SizedBox(height: 8),
                        Text(photo.fileName),
                        const SizedBox(height: 4),
                        Text(photo.path, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
