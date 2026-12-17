import 'dart:io';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'widgets/global_status.dart';
import 'pro_video.dart';
import 'video_review.dart';

class SavedVideos extends StatefulWidget {
  const SavedVideos({super.key});
  @override
  State<SavedVideos> createState() => _SavedVideosState();
}

class _SavedVideosState extends State<SavedVideos> {
  late Future<List<File>> entries = read();
  bool working = false;

  Future<List<File>> read() async {
    final result = <File>[];
    await for (final dir in (await videoRoot()).list(followLinks: false)) {
      if (dir is! Directory || !dir.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('clip-')) continue;
      await for (final file in dir.list(followLinks: false)) {
        if (file is File && (file.path.endsWith('.mp4') || file.path.endsWith('.mov')) && await file.length() > 0) {
          result.add(file);
        }
      }
    }
    result.sort((a,b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return result;
  }

  bool verified(File file) => !file.path.contains('recording.part.') &&
    File('${file.parent.path}/video.json').existsSync();

  Map<String, dynamic> metadata(File file) {
    if (!verified(file)) return {};
    try { return jsonDecode(File('${file.parent.path}/video.json').readAsStringSync()) as Map<String,dynamic>; }
    catch (_) { return {}; }
  }

  String title(File file) {
    final f = File('${file.parent.path}/title.txt');
    if (f.existsSync()) {
      try { final value = f.readAsStringSync().trim(); if (value.isNotEmpty) return value; } catch (_) {}
    }
    return file.lastModifiedSync().toLocal().toString().split('.').first;
  }

  void refresh() { if (mounted) setState(() { entries = read(); }); }

  Future<void> action(Future<void> Function() run) async {
    if (working) return;
    setState(() => working = true);
    try { await GlobalActivity.track('Managing saved video', run); }
    catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString()))); }
    finally { if (mounted) { setState(() => working = false); refresh(); } }
  }

  Future<void> rename(File file) async {
    final controller = TextEditingController(text: title(file));
    final name = await showDialog<String>(context: context, builder: (c) => AlertDialog(
      title: const Text('Rename clip'),
      content: TextField(controller: controller, maxLength: 100, autofocus: true,
        decoration: const InputDecoration(labelText: 'Clip title')),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, controller.text.trim()), child: const Text('Save'))],
    ));
    controller.dispose();
    if (name == null || name.isEmpty) return;
    await File('${file.parent.path}/title.txt').writeAsString(name, flush: true);
  }

  Future<void> export(File file) async {
    final dest = await FilePicker.platform.getDirectoryPath();
    if (dest == null) return;
    final folder = await Directory(dest).createTemp('HDRer-video-');
    final sources = [file, File('${file.parent.path}/video.json'), File('${file.parent.path}/title.txt')];
    for (final source in sources) {
      if (!await source.exists()) continue;
      final out = File('${folder.path}/${source.uri.pathSegments.last}');
      await out.create(exclusive: true);
      await source.openRead().pipe(out.openWrite());
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Original exported to ${folder.path}')));
  }

  Future<void> remove(File file) async {
    final confirm = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Delete saved recording?'),
      content: Text('This permanently deletes ${title(file)} and its capture metadata from HDRer. Exported copies are unaffected.'),
      actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete'))],
    ));
    if (confirm != true) return;
    final root = await videoRoot();
    final folder = file.parent;
    if (await FileSystemEntity.type(folder.path, followLinks: false) != FileSystemEntityType.directory ||
        await folder.parent.resolveSymbolicLinks() != await root.resolveSymbolicLinks() ||
        !folder.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('clip-')) {
      throw StateError('Not an app-owned clip.');
    }
    await folder.delete(recursive: true);
  }

  Widget entry(File file) {
    final info = metadata(file);
    final checked = info.isNotEmpty;
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title(file), style: Theme.of(context).textTheme.titleMedium),
        Text('${(file.lengthSync()/1048576).toStringAsFixed(1)} MiB · ${file.uri.pathSegments.last}'),
        if (checked) Text('${info['codec']} · ${info['width']} × ${info['height']} · ${info['requestedFps']} fps target'),
        if (!checked) const Text('Interrupted or unverified recording · original retained'),
        Wrap(spacing: 8, children: [
          TextButton(onPressed: working ? null : () => Navigator.push<void>(context,
            MaterialPageRoute(builder: (_) => VideoReview(path: file.path, title: title(file)))),
            child: const Text('Review')),
          TextButton(onPressed: working ? null : () => action(() => rename(file)), child: const Text('Rename')),
          TextButton(onPressed: working ? null : () => action(() => export(file)), child: const Text('Export')),
          TextButton(onPressed: working ? null : () => action(() => remove(file)), child: const Text('Delete')),
        ]),
      ],
    )));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved videos'), actions: [
      IconButton(tooltip: 'Refresh', onPressed: working ? null : refresh, icon: const Icon(Icons.refresh)),
    ]),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: working ? null : () async {
        await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const ProVideo()));
        refresh();
      }, icon: const Icon(Icons.videocam), label: const Text('Record video')),
    body: SafeArea(child: FutureBuilder<List<File>>(future: entries, builder: (context,snapshot) {
      if (snapshot.hasError) return Center(child: Text(snapshot.error.toString()));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final files = snapshot.data!;
      if (files.isEmpty) return const Center(child: Text('No saved videos. Tap Record video.'));
      return ListView(padding: const EdgeInsets.fromLTRB(16,8,16,96), children: [for (final file in files) entry(file)]);
    })),
  );
}
