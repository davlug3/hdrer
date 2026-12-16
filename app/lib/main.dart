import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'native/engine.dart';
import 'lens_profile.dart';
import 'raw_formats.dart';
import 'pro_camera.dart';
import 'saved_captures.dart';
import 'package:haptic_feedback/haptic_feedback.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'studio_theme.dart';
import 'studio_workflow_models.dart';
import 'widgets/organize_modal.dart';
import 'widgets/photo_edit_view.dart';
import 'widgets/photo_view_screen.dart';
import 'widgets/friendly_error_view.dart';

void main() {
  ErrorWidget.builder = (details) => FriendlyErrorView(details: details);
  runApp(const StudioApp());
}

class StudioApp extends StatelessWidget {
  const StudioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'HDRer Studio',
    theme: buildStudioTheme(brightness: Brightness.light),
    darkTheme: buildStudioTheme(brightness: Brightness.dark),
    themeMode: ThemeMode.dark,
    home: const Studio(),
  );
}

class HapticsHelper {
  HapticsHelper._();
  static bool? _canVibrate;

  static Future<void> _vibrate(HapticsType type) async {
    _canVibrate ??= await Haptics.canVibrate();
    if (_canVibrate ?? false) {
      await Haptics.vibrate(type);
    }
  }

  static Future<void> success() => _vibrate(HapticsType.success);
  static Future<void> error() => _vibrate(HapticsType.error);
  static Future<void> light() => _vibrate(HapticsType.light);
}

class _StudioChangelog {
  static const Map<String, List<String>> entries = {
    '0.1.0': [
      'Added grouped HDR, rotational panoramas, SDR stacks, and experimental LibRaw import.',
      'Added stage progress, cancellation, project reopening, and confirmed stage resets.',
    ],
  };

  static List<String> unseenChanges({
    required String lastSeen,
    required String current,
  }) {
    final lastSeenVersion = Version.parse(lastSeen);
    final currentVersion = Version.parse(current);
    final unseen = <String>[];
    for (final item in entries.entries) {
      final entryVersion = Version.parse(item.key);
      if (entryVersion > lastSeenVersion && entryVersion <= currentVersion) {
        unseen.addAll(item.value);
      }
    }
    return unseen;
  }
}

class VersionIndicator extends StatefulWidget {
  const VersionIndicator({super.key});

  @override
  State<VersionIndicator> createState() => _VersionIndicatorState();
}

class _VersionIndicatorState extends State<VersionIndicator> {
  String? _label;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) { return; }

    final name = info.appName;
    final ver = info.version;
    final build = info.buildNumber;
    setState(() {
      _label = '$name $ver ($build)';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_label == null) { return const SizedBox.shrink(); }

    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Text(
        _label!,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class Studio extends StatefulWidget {
  const Studio({super.key});
  @override
  State<Studio> createState() => _StudioState();
}

class _StudioState extends State<Studio> {
  final List<ImportedPhotoItem> _importedPhotos = [];
  final List<AngleMergeGroup> _angleGroups = [];
  final focal = TextEditingController();
  final lens = TextEditingController();
  final _lensFocus = FocusNode();
  bool _lensOptionsVisible = false;
  final listScroll = ScrollController();
  final cameraSettings = CameraSettings();

  bool calibrated = false, processing = false, busy = false;
  int tab = 0, projection = -1, stack = -1, method = 1, completed = 0, previewRevision = 0;
  int _formatFilter = 0;
  StitchSourceMode _stitchSource = StitchSourceMode.mergedAngles;
  String? stitchedOutputPath, root;
  List<String> projects = [];
  double progress = 0;
  String status = 'Ready. Select or create a project in Projects.';
  final stages = ['Register photos', 'Calibrate response', 'Merge / stitch', 'Write master', 'Generate preview'];

  static const List<String> _windowTitles = ['Projects', 'Import', 'HDR Merge', 'Stitch', 'Export'];
  static const List<IconData> _windowIcons = [
    Icons.folder_outlined,
    Icons.add_photo_alternate_outlined,
    Icons.auto_fix_high,
    Icons.panorama_horizontal_outlined,
    Icons.ios_share,
  ];

  Future<Directory> directory() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/projects');
    return d.create(recursive: true);
  }

  void _onLensFocus() {
    if (!mounted) { return; }

    if (_lensFocus.hasFocus != _lensOptionsVisible) {
      setState(() => _lensOptionsVisible = _lensFocus.hasFocus);
    }
  }

  @override
  void initState() {
    super.initState();
    _lensFocus.addListener(_onLensFocus);
    refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkChangelogAfterInit());
  }

  Future<void> _checkChangelogAfterInit() async {
    final info = await PackageInfo.fromPlatform();
    final current = info.version;
    final prefs = await SharedPreferences.getInstance();
    final lastSeen = prefs.getString('last_seen_version');
    if (lastSeen == null) {
      await prefs.setString('last_seen_version', current);
      return;
    }
    if (lastSeen == current) { return; }

    final changes = _StudioChangelog.unseenChanges(lastSeen: lastSeen, current: current);
    if (changes.isEmpty) {
      await prefs.setString('last_seen_version', current);
      return;
    }
    if (!mounted) { return; }

    FocusManager.instance.primaryFocus?.unfocus();
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text("What's new in $current"),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [for (final item in changes) Text('• $item')]),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Got it'))],
      ),
    );
    await prefs.setString('last_seen_version', current);
  }

  @override
  void dispose() {
    _lensFocus.removeListener(_onLensFocus);
    _lensFocus.dispose();
    listScroll.dispose();
    focal.dispose();
    lens.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    final d = await directory();
    final entries = await d.list(followLinks: false).where((e) => e is Directory && File('${e.path}/project.txt').existsSync()).toList();
    if (mounted) { setState(() => projects = entries.map((e) => e.path).toList()..sort()); }

  }

  Future<void> task(Future<void> Function() action) async {
    if (busy) { return; }

    setState(() { busy = true; progress = 0; });
    try {
      await action();
      await HapticsHelper.success();
    } catch (e) {
      await HapticsHelper.error();
      if (mounted) { setState(() => status = e.toString()); }

    } finally {
      if (mounted) { setState(() => busy = false); }

    }
  }

  void _applyLensPreset(String preset) { lens.text = preset; setState(() {}); }

  Future<void> newProjectDraft() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      root = null; completed = 0; _importedPhotos.clear(); _angleGroups.clear(); stitchedOutputPath = null; tab = 1;
      status = 'New project draft created. Import or capture photos.';
    });
  }
  Future<void> importPhotos() => task(() async {
    final rawMode = _formatFilter == 1 || method == 2;
    if (rawMode && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    final useMediaPicker = _formatFilter == 2 || (_formatFilter == 0 && method != 2);
    final allowedExts = switch (_formatFilter) {
      1 => ['dng', 'nef', 'arw', 'cr2', 'cr3', 'raf'],
      2 => ['jpg', 'jpeg', 'png'],
      _ => ['jpg', 'jpeg', 'png', 'dng', 'nef', 'arw', 'cr2', 'cr3', 'raf'],
    };
    final picked = useMediaPicker
        ? await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.custom, allowedExtensions: ['jpg', 'jpeg', 'png'])
        : await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.custom, allowedExtensions: allowedExts);
    if (picked == null) { return; }

    final paths = picked.files.map((f) => f.path).whereType<String>().toList();
    if (paths.length != picked.files.length) { throw StateError('Some selected files could not be read.'); }

    final remainingTotal = 64 - _importedPhotos.length;
    if (paths.isEmpty || paths.length > remainingTotal) { throw StateError('Select between 1 and $remainingTotal photos (64 max total).'); }

    final hasAnyRaw = paths.any(supportedRawName);
    if (hasAnyRaw && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    setState(() {
      if (hasAnyRaw) { method = 2; }

      final startIdx = _importedPhotos.length;
      for (var i = 0; i < paths.length; i++) {
        final idx = startIdx + i;
        _importedPhotos.add(ImportedPhotoItem(
          path: paths[i],
          angleLabel: inferAngleLabel(paths[i].split('/').last, idx, totalAngles: 2),
          exposureLabel: inferExposureLabel(paths[i].split('/').last, idx),
        ));
      }
      status = 'Imported ${paths.length} photo(s). Total: ${_importedPhotos.length}.';
    });
  });

  Future<void> captureFromCamera({bool saved = false}) => task(() async {
    if (!saved && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    final remaining = 64 - _importedPhotos.length;
    if (remaining < 2) { throw StateError('Maximum photo capacity (64) reached.'); }

    FocusManager.instance.primaryFocus?.unfocus();
    final paths = await Navigator.of(context).push<List<String>>(MaterialPageRoute(
      fullscreenDialog: !saved,
      builder: (_) => saved ? SavedCaptures(capacity: remaining) : ProCamera(settings: cameraSettings, stack: stack >= 0, remaining: remaining),
    ));
    if (!mounted || paths == null || paths.isEmpty) { return; }

    setState(() {
      method = 2;
      final startIdx = _importedPhotos.length;
      for (var i = 0; i < paths.length; i++) {
        final idx = startIdx + i;
        _importedPhotos.add(ImportedPhotoItem(
          path: paths[i],
          angleLabel: inferAngleLabel(paths[i].split('/').last, idx, totalAngles: 2),
          exposureLabel: inferExposureLabel(paths[i].split('/').last, idx),
        ));
      }
      status = 'Added ${paths.length} RAW photo(s) from ${saved ? 'Saved captures' : 'Camera'}.';
    });
  });

  void _removePhoto(int index) {
    setState(() {
      _importedPhotos.removeAt(index);
      status = 'Removed photo. ${_importedPhotos.length} photo(s) remaining.';
    });
  }

  Future<void> _viewPhoto(ImportedPhotoItem photo) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PhotoViewScreen(photo: photo)));
  }

  Future<void> _editPhoto(int index) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final updated = await Navigator.of(context).push<PhotoAdjustments>(MaterialPageRoute(builder: (_) => PhotoEditView(photo: _importedPhotos[index])));
    if (updated != null && mounted) {
      setState(() {
        _importedPhotos[index].adjustments
          ..exposureEv = updated.exposureEv
          ..contrast = updated.contrast
          ..highlights = updated.highlights
          ..shadows = updated.shadows
          ..warmth = updated.warmth
          ..saturation = updated.saturation;
        status = 'Updated pre-process settings for ${_importedPhotos[index].fileName}.';
      });
    }
  }

  Future<void> analyzeImported() => task(() async {
    if (_importedPhotos.length < 2 || _importedPhotos.length > 24) { throw StateError('Import 2–24 photos before running Analyze.'); }

    final allBitmap = _importedPhotos.every((p) => !supportedRawName(p.path));
    if (allBitmap) {
      final report = await Engine.analyze(_importedPhotos.map((p) => p.path).toList());
      final rawGroups = report['groups'] as List<List<String>>;
      if (!mounted) { return; }

      setState(() {
        for (var i = 0; i < _importedPhotos.length; i++) {
          final path = _importedPhotos[i].path;
          var assigned = 'Angle 1';
          for (var g = 0; g < rawGroups.length; g++) {
            if (rawGroups[g].contains(path)) { assigned = 'Angle ${g + 1}'; break; }
          }
          _importedPhotos[i].angleLabel = assigned;
          _importedPhotos[i].exposureLabel = inferExposureLabel(_importedPhotos[i].fileName, i);
        }
        status = 'Analyzed ${_importedPhotos.length} photos into ${rawGroups.length} angle group(s). Duplicates omitted: ${report['duplicates']}; ambiguous pairs: ${report['ambiguous']}.';
      });
    } else {
      setState(() {
        autoOrganizePhotos(_importedPhotos, angleCount: 2);
        status = 'Auto-analyzed ${_importedPhotos.length} RAW/mixed photos by angle and exposure.';
      });
    }
  });

  void _rebuildAngleGroupsFromPhotos(List<ImportedPhotoItem> photos) {
    final map = <String, List<String>>{};
    for (final p in photos) { map.putIfAbsent(p.angleLabel, () => <String>[]).add(p.path); }
    _angleGroups
      ..clear()
      ..addAll(map.entries.map((e) => AngleMergeGroup(angleLabel: e.key, photoPaths: e.value, merged: false, note: '${e.value.length} exposure(s) ready')));
  }

  Future<void> openOrganizeModal() async {
    if (_importedPhotos.isEmpty) { setState(() => status = 'Import photos first before opening Organize.'); return; }
    FocusManager.instance.primaryFocus?.unfocus();
    await Navigator.of(context).push<List<ImportedPhotoItem>>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => OrganizeModal(
        photos: _importedPhotos,
        onStartAllAutomatic: (organized) async {
          setState(() {
            _importedPhotos..clear()..addAll(organized);
            _rebuildAngleGroupsFromPhotos(_importedPhotos);
            tab = 2;
            status = 'Organized ${_importedPhotos.length} photo(s) across ${_angleGroups.length} angle(s). Ready in HDR Merge.';
          });
        },
      ),
    ));
  }
  Future<void> mergeAngleGroup(int index) => task(() async {
    if (index < 0 || index >= _angleGroups.length) { return; }

    final grp = _angleGroups[index];
    if (grp.photoPaths.length < 2) throw StateError('${grp.angleLabel} needs at least 2 exposures to merge.');
    final projRoot = root ?? '${(await directory()).path}/project-${DateTime.now().microsecondsSinceEpoch}';
    if (root == null) {
      await Engine.create(projRoot, [List<String>.of(grp.photoPaths)], method, -1, 0.0, 0);
      root = projRoot;
      await refresh();
    }
    final flag = File('$projRoot/.flutter-cancel');
    if (await flag.exists()) await flag.delete();
    setState(() => processing = true);
    try {
      await Engine.run(projRoot, completed, (p) { if (mounted) setState(() => progress = p.clamp(0, 1).toDouble()); });
      final n = await Engine.completed(projRoot);
      final previewCandidate = File('$projRoot/preview/preview.png');
      final masterCandidate = File('$projRoot/master/panorama.hdr');
      setState(() {
        completed = n; previewRevision++; grp.merged = true;
        grp.mergedOutputPath = previewCandidate.existsSync() ? previewCandidate.path : (masterCandidate.existsSync() ? masterCandidate.path : grp.photoPaths.first);
        grp.note = 'Merged (${grp.photoPaths.length} frames)';
        status = 'Merged ${grp.angleLabel}.';
      });
    } finally {
      if (mounted) { setState(() => processing = false); }

      if (await flag.exists()) await flag.delete();
    }
  });

  Future<void> runStitch({required StitchSourceMode sourceMode}) => task(() async {
    _stitchSource = sourceMode;
    List<List<String>> groupsToCreate;
    if (sourceMode == StitchSourceMode.directPhotos) {
      if (_importedPhotos.length < 2) { throw StateError('Import at least 2 photos in Import to stitch directly.'); }

      groupsToCreate = [_importedPhotos.map((p) => p.path).toList()];
    } else {
      final merged = _angleGroups.where((g) => g.merged && g.photoPaths.isNotEmpty).toList();
      if (merged.length >= 2) {
        groupsToCreate = merged.map((g) => List<String>.of(g.photoPaths)).toList();
      } else if (_angleGroups.isNotEmpty && _angleGroups.first.photoPaths.length >= 2) {
        groupsToCreate = [List<String>.of(_angleGroups.first.photoPaths)];
      } else if (_importedPhotos.length >= 2) {
        groupsToCreate = [_importedPhotos.map((p) => p.path).toList()];
      } else {
        throw StateError('Merge angles in HDR Merge or import photos first.');
      }
    }
    final profile = stack < 0 && projection >= 0 && calibrated ? parseLensProfile(lens.text) : null;
    final f = profile != null ? 0.0 : (focal.text.trim().isEmpty ? 0.0 : (double.tryParse(focal.text) ?? 0.0));
    final projPath = root ?? '${(await directory()).path}/project-${DateTime.now().microsecondsSinceEpoch}';
    if (root == null) {
      await Engine.create(projPath, groupsToCreate, method, stack >= 0 ? -1 : (projection < 0 ? 0 : projection), f, stack < 0 ? 0 : stack, profile: profile);
      root = projPath;
      await refresh();
    }
    final flag = File('$projPath/.flutter-cancel');
    if (await flag.exists()) await flag.delete();
    setState(() => processing = true);
    try {
      while (true) {
        final doneCount = await Engine.completed(projPath);
        if (doneCount >= 5) { break; }

        await Engine.run(projPath, doneCount, (p) { if (mounted) setState(() => progress = p.clamp(0, 1).toDouble()); });
      }
      final finalDone = await Engine.completed(projPath);
      final pano = File('$projPath/master/panorama.hdr');
      final prev = File('$projPath/preview/preview.png');
      setState(() {
        completed = finalDone; previewRevision++;
        stitchedOutputPath = pano.existsSync() ? pano.path : (prev.existsSync() ? prev.path : null);
        status = 'Stitch workflow completed ($finalDone/5 stages).';
      });
    } finally {
      if (mounted) { setState(() => processing = false); }

      if (await flag.exists()) await flag.delete();
    }
  });

  Future<void> exportFile(String name) => task(() async {
    final path = root;
    if (path == null) { throw StateError('Open or run a project first.'); }

    final source = File('$path/$name');
    if (!await source.exists()) throw StateError('Generate this output first.');
    final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Choose export folder');
    if (folder == null) { return; }

    final target = File('$folder/${name.split('/').last}');
    if (await target.exists()) throw StateError('Destination exists. Choose another folder.');
    await target.create(exclusive: true);
    try { await source.openRead().pipe(target.openWrite()); } catch (_) { await target.delete(); rethrow; }
    if (mounted) setState(() => status = 'Exported to ${target.path}');
  });

  Future<void> cleanup(String path) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final yes = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('Delete this project?'),
      content: const Text('Deletes all project copies and generated outputs. Original imported photos are not modified. Export results first.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete project')),
      ],
    ));
    if (yes != true) { return; }

    await task(() async {
      final base = await directory();
      final candidate = Directory(path);
      if (!projects.contains(path) || candidate.parent.path != base.path || await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.directory) {
        throw StateError('Not an app-owned project.');
      }
      await candidate.delete(recursive: true);
      if (mounted) setState(() { if (root == path) { root = null; completed = 0; stitchedOutputPath = null; } status = 'Project deleted.'; });
      await refresh();
    });
  }

  Future<void> open(String path) => task(() async {
    final n = await Engine.completed(path);
    if (mounted) setState(() { root = path; completed = n; tab = 2; status = 'Project opened.'; });
  });

  void _selectWindow(int next) {
    if (next == tab) {
      if (listScroll.hasClients && listScroll.offset > 0) {
        listScroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
      }
      return;
    }
    HapticsHelper.light();
    setState(() => tab = next);
  }
  Widget _buildProjectsWindow() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Row(children: [
      Text('Projects', style: Theme.of(context).textTheme.titleLarge),
      const Spacer(),
      FilledButton.icon(onPressed: busy ? null : newProjectDraft, icon: const Icon(Icons.add), label: const Text('New')),
    ]),
    const SizedBox(height: 12),
    if (projects.isEmpty)
      const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No saved projects yet. Tap New to start.')))
    else
      for (final proj in projects)
        Card(child: ListTile(
          title: Text(proj.split('/').last),
          subtitle: Text(proj, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: busy ? null : () => open(proj),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(onPressed: busy ? null : () => open(proj), child: const Text('Open')),
            TextButton(onPressed: busy ? null : () => cleanup(proj), child: const Text('Delete')),
          ]),
        )),
  ]);
  Widget _buildImportWindow() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Import', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilledButton.icon(onPressed: busy ? null : importPhotos, icon: const Icon(Icons.add_photo_alternate), label: const Text('+ Import Photos')),
      if (Platform.isAndroid || Platform.isIOS) ...[
        FilledButton.tonalIcon(onPressed: busy ? null : () => captureFromCamera(), icon: const Icon(Icons.camera_alt_outlined), label: const Text('+ Camera')),
        TextButton.icon(onPressed: busy ? null : () => captureFromCamera(saved: true), icon: const Icon(Icons.photo_library_outlined), label: const Text('Saved captures')),
      ],
      DropdownButton<int>(
        value: _formatFilter,
        items: const [
          DropdownMenuItem(value: 0, child: Text('Format: RAW / JPG / PNG')),
          DropdownMenuItem(value: 1, child: Text('Format: RAW (DNG/NEF/ARW/CR2/CR3/RAF)')),
          DropdownMenuItem(value: 2, child: Text('Format: JPG / PNG')),
        ],
        onChanged: busy ? null : (v) { if (v != null) { setState(() { _formatFilter = v; if (v == 1) { method = 2; } }); } },
      ),
    ]),
    const SizedBox(height: 14),
    Text('Photos (${_importedPhotos.length}):', style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 8),
    if (_importedPhotos.isEmpty)
      const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No photos imported yet. Tap + Import Photos or + Camera.')))
    else
      for (var idx = 0; idx < _importedPhotos.length; idx++)
        Card(child: ListTile(
          title: Text('Photo ${idx + 1} · ${_importedPhotos[idx].fileName}'),
          subtitle: Text('${_importedPhotos[idx].angleLabel} · ${_importedPhotos[idx].exposureLabel}${_importedPhotos[idx].adjustments.isModified ? ' · Edited' : ''}'),
          trailing: Wrap(spacing: 4, children: [
            TextButton(onPressed: busy ? null : () => _viewPhoto(_importedPhotos[idx]), child: const Text('view')),
            TextButton(onPressed: busy ? null : () => _removePhoto(idx), child: const Text('remove')),
            TextButton(onPressed: busy ? null : () => _editPhoto(idx), child: const Text('edit')),
          ]),
        )),
    const SizedBox(height: 14),
    Wrap(spacing: 10, runSpacing: 10, children: [
      OutlinedButton.icon(onPressed: busy || _importedPhotos.isEmpty ? null : analyzeImported, icon: const Icon(Icons.analytics_outlined), label: const Text('Analyze')),
      FilledButton.icon(onPressed: busy || _importedPhotos.isEmpty ? null : openOrganizeModal, icon: const Icon(Icons.grid_view), label: const Text('Organize')),
    ]),
  ]);
  Widget _buildMergeWindow(TextStyle monoStyle) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('HDR Merge', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    if (_angleGroups.isEmpty)
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('No organized angles yet.'),
        const SizedBox(height: 8),
        FilledButton(onPressed: busy || _importedPhotos.isEmpty ? null : openOrganizeModal, child: const Text('Organize photos')),
      ])))
    else
      for (var gIdx = 0; gIdx < _angleGroups.length; gIdx++)
        Card(margin: const EdgeInsets.only(bottom: 12), child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(_angleGroups[gIdx].angleLabel, style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            Text(_angleGroups[gIdx].merged ? 'Merged' : 'Pending', style: monoStyle.copyWith(fontSize: 12, color: _angleGroups[gIdx].merged ? StudioColors.accentSuccess : StudioColors.textMuted)),
          ]),
          const SizedBox(height: 6),
          Text('${_angleGroups[gIdx].photoPaths.length} photo(s) · ${_angleGroups[gIdx].note}'),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(onPressed: busy ? null : () => mergeAngleGroup(gIdx), child: const Text('merge')),
            OutlinedButton(onPressed: busy ? null : () => setState(() {
              _angleGroups[gIdx].note = 'Ghost de-ghosting: auto';
              status = 'Updated options for ${_angleGroups[gIdx].angleLabel}.';
            }), child: const Text('other options')),
          ]),
          if (_angleGroups[gIdx].merged && _angleGroups[gIdx].mergedOutputPath != null) ...[
            const SizedBox(height: 12),
            Container(height: 180, width: double.infinity, decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)), clipBehavior: Clip.antiAlias, child: !supportedRawName(_angleGroups[gIdx].mergedOutputPath!) && File(_angleGroups[gIdx].mergedOutputPath!).existsSync() ? Image.file(File(_angleGroups[gIdx].mergedOutputPath!), key: ValueKey('merge-$gIdx-$previewRevision'), fit: BoxFit.cover) : Center(child: Text('Merged preview ready: ${_angleGroups[gIdx].angleLabel}'))),
          ],
        ]))),
  ]);

  Widget _buildStitchWindow(File? preview) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Stitch', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    DropdownButtonFormField<StitchSourceMode>(
      initialValue: _stitchSource,
      decoration: const InputDecoration(labelText: 'Stitch source'),
      items: const [
        DropdownMenuItem(value: StitchSourceMode.mergedAngles, child: Text('Outputs of HDR Merge')),
        DropdownMenuItem(value: StitchSourceMode.directPhotos, child: Text('Direct photo imports from Import')),
      ],
      onChanged: busy ? null : (v) { if (v != null) { setState(() => _stitchSource = v); } },
    ),
    const SizedBox(height: 12),
    DropdownButtonFormField<int>(
      initialValue: projection,
      decoration: const InputDecoration(labelText: 'Projection'),
      items: const [
        DropdownMenuItem(value: -1, child: Text('Planar')),
        DropdownMenuItem(value: 0, child: Text('Spherical')),
        DropdownMenuItem(value: 1, child: Text('Cylindrical')),
      ],
      onChanged: busy ? null : (v) => setState(() => projection = v!),
    ),
    if (projection >= 0) ...[
      SwitchListTile(title: const Text('Use calibrated lens profile'), value: calibrated, onChanged: busy ? null : (v) {
        HapticsHelper.light();
        setState(() => calibrated = v);
      }),
      if (calibrated) ...[
        TextField(controller: lens, focusNode: _lensFocus, enabled: !busy, maxLines: 3, onTap: () { if (!_lensOptionsVisible) { setState(() => _lensOptionsVisible = true); } }, decoration: const InputDecoration(labelText: 'Lens profile', helperText: 'width, height, fx, fy, cx, cy, k1, k2, p1, p2, k3', helperMaxLines: 2)),
        if (_lensOptionsVisible || lens.text.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            ActionChip(label: const Text('4000×3000 preset'), onPressed: busy ? null : () => _applyLensPreset('4000, 3000, 2800.0, 2800.0, 2000.0, 1500.0, 0.0, 0.0, 0.0, 0.0, 0.0')),
            ActionChip(label: const Text('Clear'), onPressed: busy ? null : () => _applyLensPreset('')),
          ]),
        ],
      ] else
        TextField(controller: focal, enabled: !busy, decoration: const InputDecoration(labelText: 'Focal ratio (blank = auto)')),
    ],
    const SizedBox(height: 14),
    Wrap(spacing: 10, runSpacing: 10, children: [
      FilledButton.icon(onPressed: busy ? null : () => runStitch(sourceMode: _stitchSource), icon: const Icon(Icons.panorama_horizontal), label: const Text('Run Stitch')),
      if (processing && root != null) OutlinedButton(onPressed: () => File('$root/.flutter-cancel').writeAsString('cancel'), child: const Text('Cancel')),
    ]),
    const SizedBox(height: 16),
    Text('Stitch output preview', style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 8),
    if (preview != null && preview.existsSync())
      InteractiveViewer(child: Image.file(preview, key: ValueKey('stitch-$root-$previewRevision'), cacheWidth: 1600))
    else if (stitchedOutputPath != null && File(stitchedOutputPath!).existsSync())
      Text('Stitched output ready: $stitchedOutputPath')
    else
      const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No stitched output preview generated yet.'))),
  ]);
  Widget _buildExportWindow() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Export', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    if (root == null)
      const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No active project outputs to export yet.')))
    else ...[
      if (File('$root/preview/preview.png').existsSync())
        Card(child: ListTile(title: const Text('Preview image (preview.png)'), subtitle: Text('$root/preview/preview.png'), trailing: FilledButton(onPressed: busy ? null : () => exportFile('preview/preview.png'), child: const Text('Export')))),
      for (final name in ['master/panorama.hdr', 'master/stack.png'])
        if (File('$root/$name').existsSync())
          Card(child: ListTile(title: Text('Master output (${name.split('/').last})'), subtitle: Text('$root/$name'), trailing: FilledButton(onPressed: busy ? null : () => exportFile(name), child: const Text('Export')))),
      if (!File('$root/preview/preview.png').existsSync() && !File('$root/master/panorama.hdr').existsSync() && !File('$root/master/stack.png').existsSync())
        const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('Run HDR Merge or Stitch first to generate exportable outputs.'))),
    ],
  ]);

  @override
  Widget build(BuildContext context) {
    final preview = root == null ? null : File('$root/preview/preview.png');
    final bp = studioBreakpointForWidth(MediaQuery.sizeOf(context).width);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bottomPad = bottomInset > 20 ? bottomInset : 20.0;
    const monoStyle = TextStyle(fontFamily: 'JetBrains Mono', fontFamilyFallback: ['Fira Code', 'SF Mono', 'monospace'], fontFeatures: [FontFeature.tabularFigures()], color: StudioColors.textSecondary);
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Container(width: 8, height: 8, decoration: const BoxDecoration(color: StudioColors.accentPrimary, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Text('HDRer · ${_windowTitles[tab]}'),
        ]),
        actions: [
          if (bp != StudioBreakpoint.mobile)
            Padding(padding: const EdgeInsets.only(right: 12), child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [for (var i = 0; i < _windowTitles.length; i++) ButtonSegment<int>(value: i, label: Text(_windowTitles[i]), icon: Icon(_windowIcons[i], size: 16))],
              selected: {tab},
              onSelectionChanged: busy ? null : (s) => _selectWindow(s.first),
            )),
        ],
      ),
      bottomNavigationBar: bp == StudioBreakpoint.mobile ? NavigationBar(selectedIndex: tab, onDestinationSelected: busy ? null : _selectWindow, destinations: [for (var i = 0; i < _windowTitles.length; i++) NavigationDestination(icon: Icon(_windowIcons[i]), label: _windowTitles[i])]) : null,
      body: Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: bp == StudioBreakpoint.desktop ? 1120 : 760), child: ListView(
        controller: listScroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(20, 20, 20, bottomPad),
        children: [
          Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: busy ? StudioColors.accentPrimary : StudioColors.accentSuccess, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text(busy ? 'BENCH ACTIVE' : 'NOMINAL', style: monoStyle.copyWith(fontSize: 11, color: StudioColors.textAccent)),
              const Spacer(),
              Text(root == null ? 'NO PROJECT' : root!.split('/').last, style: monoStyle.copyWith(fontSize: 11, color: StudioColors.textMuted)),
            ]),
            const SizedBox(height: 6),
            Text(status, style: Theme.of(context).textTheme.bodyMedium),
          ]))),
          if (busy) ...[const SizedBox(height: 8), LinearProgressIndicator(value: progress == 0 ? null : progress)],
          const SizedBox(height: 16),
          if (tab == 0) _buildProjectsWindow(),
          if (tab == 1) _buildImportWindow(),
          if (tab == 2) _buildMergeWindow(monoStyle),
          if (tab == 3) _buildStitchWindow(preview),
          if (tab == 4) _buildExportWindow(),
        ],
      ))),
    );
  }
}
