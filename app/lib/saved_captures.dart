import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'pro_camera.dart';

class SavedCaptures extends StatelessWidget {
  const SavedCaptures({super.key, required this.capacity});
  final int capacity;

  Future<List<List<File>>> read() async {
    final captures = <List<File>>[];
    await for (final dir in (await captureRoot()).list(followLinks: false)) {
      if (dir is! Directory) continue;
      final files = await dir.list(followLinks: false)
          .where((f) => f is File && f.path.endsWith('.dng'))
          .cast<File>().toList();
      files.sort((a,b) => a.path.compareTo(b.path));
      if (files.isNotEmpty) captures.add(files);
    }
    captures.sort((a,b) => b.first.lastModifiedSync().compareTo(a.first.lastModifiedSync()));
    return captures;
  }

  Future<void> export(BuildContext context, List<File> files) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final destination = await FilePicker.platform.getDirectoryPath();
      if (destination == null) return;
      final folder = await Directory(destination).createTemp('HDRer-');
      for (final file in files) {
        final out = File('${folder.path}/${file.uri.pathSegments.last}');
        await out.create(exclusive: true);
        await file.openRead().pipe(out.openWrite());
      }
      if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text('Saved to ${folder.path}')));
    } catch (e) {
      if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text('Export stopped. $e')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved captures')),
    body: SafeArea(child: FutureBuilder<List<List<File>>>(
      future: read(),
      builder: (context,snapshot) {
        if (snapshot.hasError) return Center(child: Text(snapshot.error.toString()));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final sets = snapshot.data!;
        if (sets.isEmpty) return const Center(child: Text('No RAW captures yet.'));
        return ListView(padding: const EdgeInsets.all(16),children: [
          const Text('Original DNG files stay on this device after you delete a project.'),
          for (final files in sets) entry(context,files),
        ]);
      },
    )));

  Widget entry(BuildContext context,List<File> files) {
    final marker = File('${files.first.parent.path}/complete');
    final complete = marker.existsSync() && marker.readAsStringSync() == '${files.length}';
    return Card(child: Padding(padding: const EdgeInsets.all(12),child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${files.first.lastModifiedSync().toLocal().toString().split(".").first} · ${files.length} DNG'),
        if (!complete) const Text('Interrupted capture • Export only'),
        Wrap(children: [
          TextButton(onPressed: complete && files.length <= capacity
              ? () => Navigator.pop(context,files.map((f)=>f.path).toList()) : null,
              child: const Text('Add angle')),
          TextButton(onPressed: () => export(context,files),child: const Text('Export originals')),
        ]),
      ])));
  }
}
