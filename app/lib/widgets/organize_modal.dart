import 'dart:io';
import 'package:flutter/material.dart';
import '../raw_formats.dart';
import '../studio_workflow_models.dart';

class OrganizeModal extends StatefulWidget {
  const OrganizeModal({
    super.key,
    required this.photos,
    required this.onStartAllAutomatic,
  });

  final List<ImportedPhotoItem> photos;
  final Future<void> Function(List<ImportedPhotoItem> organized) onStartAllAutomatic;

  @override
  State<OrganizeModal> createState() => _OrganizeModalState();
}

class _OrganizeModalState extends State<OrganizeModal> {
  late List<ImportedPhotoItem> _draft;
  int _angleBuckets = 1;
  bool _running = false;

  static const List<String> _angleOptions = [
    'Unassigned',
    'Angle 1',
    'Angle 2',
    'Angle 3',
    'Angle 4',
    'Angle 5',
    'Angle 6',
  ];

  static const List<String> _exposureOptions = [
    '-2.0 EV',
    '-1.0 EV',
    '0.0 EV',
    '+1.0 EV',
    '+2.0 EV',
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
          ),
        )
        .toList();
    autoOrganizePhotos(_draft, angleCount: _angleBuckets);
  }

  void _recomputeAuto() {
    setState(() {
      autoOrganizePhotos(_draft, angleCount: _angleBuckets);
    });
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
          padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset > 12 ? bottomInset : 12),
          child: FilledButton.icon(
            onPressed: _running || _draft.isEmpty
                ? null
                : () async {
                    setState(() => _running = true);
                    try {
                      await widget.onStartAllAutomatic(_draft);
                      if (context.mounted) Navigator.of(context).pop(_draft);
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
            label: Text(_running ? 'Running automatic workflow…' : 'Start all automatic'),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const Text('Auto angles:'),
              const SizedBox(width: 12),
              for (final n in [1, 2, 3, 4])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('$n'),
                    selected: _angleBuckets == n,
                    onSelected: _running
                        ? null
                        : (_) {
                            _angleBuckets = n;
                            _recomputeAuto();
                          },
                  ),
                ),
            ],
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
                                initialValue: _angleOptions.contains(_draft[i].angleLabel)
                                    ? _draft[i].angleLabel
                                    : _angleOptions.first,
                                decoration: const InputDecoration(
                                  labelText: 'Angle (auto-detected)',
                                  isDense: true,
                                ),
                                items: [
                                  for (final opt in _angleOptions)
                                    DropdownMenuItem(value: opt, child: Text(opt)),
                                ],
                                onChanged: _running
                                    ? null
                                    : (v) {
                                        if (v != null) {
                                          setState(() => _draft[i].angleLabel = v);
                                        }
                                      },
                              ),
                              const SizedBox(height: 8),
                              DropdownButtonFormField<String>(
                                initialValue: _exposureOptions.contains(_draft[i].exposureLabel)
                                    ? _draft[i].exposureLabel
                                    : '0.0 EV',
                                decoration: const InputDecoration(
                                  labelText: 'Exposure (auto-detected)',
                                  isDense: true,
                                ),
                                items: [
                                  for (final ev in _exposureOptions)
                                    DropdownMenuItem(value: ev, child: Text(ev)),
                                ],
                                onChanged: _running
                                    ? null
                                    : (v) {
                                        if (v != null) {
                                          setState(() => _draft[i].exposureLabel = v);
                                        }
                                      },
                              ),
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
