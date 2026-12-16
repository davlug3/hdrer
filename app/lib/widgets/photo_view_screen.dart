import 'package:flutter/material.dart';
import 'full_photo_preview.dart';
import '../studio_workflow_models.dart';

class PhotoViewScreen extends StatelessWidget {
  const PhotoViewScreen({super.key, required this.photo});
  final ImportedPhotoItem photo;

  @override
  Widget build(BuildContext context) {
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
              child: FullPhotoPreview(path: photo.path),
            ),
          ),
        ],
      ),
    );
  }
}
