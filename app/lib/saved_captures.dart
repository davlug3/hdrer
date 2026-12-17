import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'pro_camera.dart';

class SavedCaptures extends StatefulWidget {
  const SavedCaptures({super.key, required this.capacity});
  final int capacity;

  @override
  State<SavedCaptures> createState() => _SavedCapturesState();
}

class _SavedCapturesState extends State<SavedCaptures> {
  late Future<List<List<File>>> _future = _read();

  Future<List<List<File>>> _read() async {
    final captures = <List<File>>[];
    await for (final dir in (await captureRoot()).list(followLinks: false)) {
      if (dir is! Directory) continue;
      final files = await dir
          .list(followLinks: false)
          .where((f) => f is File && (f.path.endsWith('.dng') || f.path.endsWith('.jpg')))
          .cast<File>()
          .toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      if (files.isNotEmpty) captures.add(files);
    }
    captures.sort((a, b) => b.first.lastModifiedSync().compareTo(a.first.lastModifiedSync()));
    return captures;
  }

  Future<void> _export(BuildContext context, List<File> files) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final destination = await FilePicker.platform.getDirectoryPath();
      if (destination == null) return;
      final folder = await Directory(destination).createTemp('HDRer-');
      for (final file in files) {
        final out = File('${folder.path}/${file.uri.pathSegments.last}');
        await out.create(exclusive: true);
        await file.openRead().pipe(out.openWrite());
        final meta = File(file.path.replaceFirst(RegExp(r'\.(dng|jpg)
      }
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Saved to ${folder.path}')));
      }
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Export stopped. $e')));
      }
    }
  }

  Future<void> _deleteCapture(BuildContext context, List<File> files) async {
    final messenger = ScaffoldMessenger.of(context);
    final dir = files.first.parent;
    final root = await captureRoot();
    if (!context.mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete saved capture?'),
        content: Text('Removes ${files.length} photo(s) in ${dir.uri.pathSegments.where((s) => s.isNotEmpty).last}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      if (dir.parent.path != root.path ||
          await FileSystemEntity.type(dir.path, followLinks: false) != FileSystemEntityType.directory) {
        throw StateError('Not an app-owned capture folder.');
      }
      await dir.delete(recursive: true);
      if (!mounted) return;
      setState(() => _future = _read());
      if (messenger.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('Deleted capture set.')));
      }
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Could not delete capture. $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Saved captures')),
        body: SafeArea(
          child: FutureBuilder<List<List<File>>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.hasError) return Center(child: Text(snapshot.error.toString()));
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              final sets = snapshot.data!;
              if (sets.isEmpty) return const Center(child: Text('No camera captures yet.'));
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Text('Original camera files stay on this device after you delete a project.'),
                  const SizedBox(height: 8),
                  for (final files in sets) _entry(context, files),
                ],
              );
            },
          ),
        ),
      );

  Widget _entry(BuildContext context, List<File> files) {
    final marker = File('${files.first.parent.path}/complete');
    final complete = marker.existsSync() && marker.readAsStringSync() == '${files.length}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${files.first.lastModifiedSync().toLocal().toString().split(".").first} · ${files.length} ${files.first.path.endsWith('.dng') ? 'DNG' : 'JPEG'}'),
            if (!complete) const Text('Interrupted capture • Export only'),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: complete && files.length <= widget.capacity
                      ? () => Navigator.pop(context, files.map((f) => f.path).toList())
                      : null,
                  child: const Text('Add angle'),
                ),
                TextButton(
                  onPressed: () => _export(context, files),
                  child: const Text('Export originals'),
                ),
                TextButton(
                  onPressed: () => _deleteCapture(context, files),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
), '.json'));
        if (await meta.exists()) {
          final metaOut = File('${folder.path}/${meta.uri.pathSegments.last}');
          await metaOut.create(exclusive: true);
          await meta.openRead().pipe(metaOut.openWrite());
        }
      }
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Saved to ${folder.path}')));
      }
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Export stopped. $e')));
      }
    }
  }

  Future<void> _deleteCapture(BuildContext context, List<File> files) async {
    final messenger = ScaffoldMessenger.of(context);
    final dir = files.first.parent;
    final root = await captureRoot();
    if (!context.mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete saved capture?'),
        content: Text('Removes ${files.length} photo(s) in ${dir.uri.pathSegments.where((s) => s.isNotEmpty).last}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      if (dir.parent.path != root.path ||
          await FileSystemEntity.type(dir.path, followLinks: false) != FileSystemEntityType.directory) {
        throw StateError('Not an app-owned capture folder.');
      }
      await dir.delete(recursive: true);
      if (!mounted) return;
      setState(() => _future = _read());
      if (messenger.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('Deleted capture set.')));
      }
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Could not delete capture. $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Saved captures')),
        body: SafeArea(
          child: FutureBuilder<List<List<File>>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.hasError) return Center(child: Text(snapshot.error.toString()));
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              final sets = snapshot.data!;
              if (sets.isEmpty) return const Center(child: Text('No camera captures yet.'));
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Text('Original camera files stay on this device after you delete a project.'),
                  const SizedBox(height: 8),
                  for (final files in sets) _entry(context, files),
                ],
              );
            },
          ),
        ),
      );

  Widget _entry(BuildContext context, List<File> files) {
    final marker = File('${files.first.parent.path}/complete');
    final complete = marker.existsSync() && marker.readAsStringSync() == '${files.length}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${files.first.lastModifiedSync().toLocal().toString().split(".").first} · ${files.length} ${files.first.path.endsWith('.dng') ? 'DNG' : 'JPEG'}'),
            if (!complete) const Text('Interrupted capture • Export only'),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: complete && files.length <= widget.capacity
                      ? () => Navigator.pop(context, files.map((f) => f.path).toList())
                      : null,
                  child: const Text('Add angle'),
                ),
                TextButton(
                  onPressed: () => _export(context, files),
                  child: const Text('Export originals'),
                ),
                TextButton(
                  onPressed: () => _deleteCapture(context, files),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
