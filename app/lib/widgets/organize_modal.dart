import 'dart:io';
import 'package:flutter/material.dart';
import 'global_status.dart';
import '../raw_formats.dart';
import '../native/engine.dart';
import '../studio_workflow_models.dart';

class OrganizeModal extends StatefulWidget {
  const OrganizeModal({
    super.key,
    required this.photos,
    required this.onStartAllAutomatic,
  });

  final List<ImportedPhotoItem> photos;
  final Future<void> Function(List<ImportedPhotoItem> organized)
  onStartAllAutomatic;

  @override
  State<OrganizeModal> createState() => _OrganizeModalState();
}

class _OrganizeModalState extends State<OrganizeModal> {
  late List<ImportedPhotoItem> _draft;
  bool _running = false;
  String _message = 'Review angles. Shutter times come from metadata.';
  final _angleOptions = [
    unassigned,
    excluded,
    for (var i = 1; i <= 16; i++) 'Angle $i',
  ];

  @override
  void initState() {
    super.initState();
    _draft = widget.photos
        .map(
          (p) => ImportedPhotoItem(
            path: p.path,
            angleLabel: p.angleLabel,
            exposureLabel: p.exposureLabel,
            adjustments: p.adjustments.copy(),
            adjustmentHistory: p.adjustmentHistory,
          ),
        )
        .toList();
    if (_draft.any((p) => p.angleLabel == unassigned)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _recomputeAuto();
      });
    }
  }

  Future<void> _recomputeAuto() async {
    setState(() => _running = true);
    try {
      _message = await GlobalActivity.track('Detecting angle groups', () => detectGroups(_draft));
    } catch (e) {
      _message = 'Detection failed. Assign angles manually. $e';
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Widget _previewThumb(String path) {
    final file = File(path);
    final isImagePreview = !supportedRawName(path) && file.existsSync();
    return Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: isImagePreview
          ? Image.file(
              file,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const Icon(Icons.raw_on_outlined),
            )
          : const Icon(Icons.raw_on_outlined),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Organize'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: _running ? null : () => Navigator.of(context).pop(),
        ),
        actions: [
          TextButton(
            onPressed: _running ? null : _recomputeAuto,
            child: const Text('Re-detect'),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            8,
            16,
            bottomInset > 12 ? bottomInset : 12,
          ),
          child: FilledButton.icon(
            onPressed: _running || _draft.isEmpty
                ? null
                : () async {
                    setState(() => _running = true);
                    try {
                      organizedGroups(_draft);
                      await widget.onStartAllAutomatic(_draft);
                      if (context.mounted) Navigator.of(context).pop(_draft);
                    } on FormatException catch (e) {
                      if (mounted) setState(() => _message = e.message);
                    } finally {
                      if (mounted) setState(() => _running = false);
                    }
                  },
            icon: _running
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome),
            label: Text(_running ? 'Checking angles…' : 'Use groups'),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_running) const LinearProgressIndicator(),
          Text(_message),
          TextButton(
            onPressed: _running
                ? null
                : () => setState(() {
                    for (final p in _draft) {
                      if (p.angleLabel == unassigned) p.angleLabel = 'Angle 1';
                    }
                  }),
            child: const Text('Assign unassigned photos to Angle 1'),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _draft.length; i++)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Photo ${i + 1}: ${_draft[i].fileName}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _previewThumb(_draft[i].path),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              DropdownButtonFormField<String>(
                                key: ValueKey(
                                  'angle-$i-${_draft[i].angleLabel}',
                                ),
                                isExpanded: true,
                                initialValue:
                                    _angleOptions.contains(_draft[i].angleLabel)
                                    ? _draft[i].angleLabel
                                    : _angleOptions.first,
                                decoration: const InputDecoration(
                                  labelText: 'Angle',
                                  isDense: true,
                                ),
                                items: [
                                  for (final opt in _angleOptions)
                                    DropdownMenuItem(
                                      value: opt,
                                      child: Text(opt),
                                    ),
                                ],
                                onChanged: _running
                                    ? null
                                    : (v) {
                                        if (v != null) {
                                          setState(
                                            () => _draft[i].angleLabel = v,
                                          );
                                        }
                                      },
                              ),
                              const SizedBox(height: 8),
                              Text(_draft[i].exposureLabel),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Future<String> detectGroups(List<ImportedPhotoItem> photos) async {
  autoOrganizePhotos(photos);
  if (photos.length < 2 ||
      photos.length > 24) {
    return 'Using capture groups and filename hints. Assign remaining angles manually.';
  }
  final report = await Engine.analyze(photos.map((p) => p.path).toList());
  final ambiguous = report['ambiguous'] as int;
  applyAnalysis(
    photos,
    report['groups'] as List<List<String>>,
    ambiguous: ambiguous,
  );
  final remaining = photos.where((p) => p.angleLabel == unassigned).length;
  return '${report['duplicates']} duplicates excluded · $ambiguous ambiguous pairs · $remaining unassigned. Review before merging.';
}
