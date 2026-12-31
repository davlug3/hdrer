import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'diagnostic_log.dart';
import 'widgets/global_status.dart';
import 'widgets/diagnostics_screen.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'native/engine.dart';
import 'native/background_render.dart';
import 'display_settings.dart';
import 'development_settings.dart';
import 'widgets/develop_dialog.dart';
import 'widgets/batch_presets.dart';
import 'studio_render.dart';
import 'stage_manager.dart';
import 'merge_settings.dart';
import 'widgets/merge_settings_dialog.dart';
import 'studio_workspace.dart';
import 'raw_formats.dart';
import 'pro_camera.dart';
import 'saved_captures.dart';
import 'saved_videos.dart';
import 'package:haptic_feedback/haptic_feedback.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'studio_theme.dart';
import 'studio_workflow_models.dart';
import 'widgets/organize_modal.dart';
import 'widgets/photo_view_screen.dart';
import 'widgets/angle_photo_grid.dart';
import 'angle_batch.dart';
import 'widgets/result_viewer.dart';
import 'widgets/friendly_error_view.dart';

const _buildSha = String.fromEnvironment('HDRER_BUILD_SHA');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DiagnosticLog.initialize();
  // Dedupe identical errors within 2s: a rebuild-loop fault otherwise
  // floods the log/main thread every frame and can ANR the app.
  String? lastError;
  var duplicateErrors = 0;
  var lastErrorAt = DateTime.fromMillisecondsSinceEpoch(0);
  void reportError(String area, String message) {
    final now = DateTime.now();
    if (message == lastError && now.difference(lastErrorAt).inSeconds < 2) {
      duplicateErrors++;
      return;
    }
    if (duplicateErrors > 0) {
      DiagnosticLog.event(area, 'Previous error repeated $duplicateErrors time(s) (suppressed)');
      duplicateErrors = 0;
    }
    lastError = message;
    lastErrorAt = now;
    DiagnosticLog.event(area, message);
  }

  FlutterError.onError = (details) {
    reportError('flutter', '${details.exceptionAsString()} • ${details.stack ?? ""}');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    reportError('uncaught', '$error • $stack');
    return false;
  };
  try {
    final info = await PackageInfo.fromPlatform();
    DiagnosticLog.event('app', '${info.packageName} ${info.version}+${info.buildNumber}${_buildSha.isEmpty ? '' : ' · $_buildSha'}');
  } catch (_) {}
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
    builder: (context, child) => GlobalStatus(child: child ?? const SizedBox.shrink()),
  );
}

class HapticsHelper {
  HapticsHelper._();
  static bool? _canVibrate;

  static Future<void> _vibrate(HapticsType type) async {
    try {
      _canVibrate ??= await Haptics.canVibrate();
      if (_canVibrate ?? false) await Haptics.vibrate(type);
    } catch (_) {
      // An Activity can be detached while background rendering finishes.
    }
  }

  static Future<void> success() => _vibrate(HapticsType.success);
  static Future<void> error() => _vibrate(HapticsType.error);
  static Future<void> light() => _vibrate(HapticsType.light);
}

class _StudioChangelog {
  static const Map<String, List<String>> entries = {
    '0.1.10': [
      'Use Add mask to pick colors, refine HSL ranges, preview the matte and limit a correction to a window.',
    ],
    '0.1.9': [
      'Full-width sliders, point curves, local masks and selective batch presets for photos and angles.',
    ],
    '0.1.8': [
      'Android RAW exposure brackets use stabilized bursts with locked focus and white balance, timestamp matching and background DNG saving.',
    ],
    '0.1.7': [
      'Save presets and tap adjustment values to type beyond the slider range. More compact controls and navigation.',
    ],
    '0.1.6': [
      'One Edit button per photo. Adjustments apply to the next merge and individual exports.',
    ],
    '0.1.5': [
      'Edit imported photos, merged angles and panoramas with levels, RGB curves, HSL, tone mapping and noise reduction.',
      'Export a standalone 16-bit PNG without changing your original or its merge settings.',
    ],
    '0.1.4': [
      'See original photo thumbnails for every angle and merge all pending angles in one background job.',
    ],
    '0.1.3': [
      'Android renders continue while HDRer is minimized, with an ongoing progress notification.',
    ],
    '0.1.2': [
      'Reduced duplicate RAW and alignment storage; added storage estimates, cache cleanup and low-storage mode.',
    ],
    '0.1.1': [
      'Restored compatibility with existing RAW projects and added visible app version and build information.',
    ],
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
    try {
      final info = await PackageInfo.fromPlatform();
      final sha = _buildSha.length > 7 ? _buildSha.substring(0, 7) : _buildSha;
      if (!mounted) return;
      setState(() => _label = 'v${info.version} · build ${info.buildNumber}${sha.isEmpty ? '' : ' · $sha'}');
    } catch (_) {
      if (mounted) setState(() => _label = 'Version unavailable');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _buildSha.isEmpty ? (_label ?? 'Loading version') : '${_label ?? 'Version'}\n$_buildSha',
      child: Text(
        _label ?? 'Loading version…',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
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

class _StudioState extends State<Studio> with WidgetsBindingObserver {
  static const _lastWorkspaceKey = "last_workspace";
  final List<ImportedPhotoItem> _importedPhotos = [];
  final List<AngleMergeGroup> _angleGroups = [];
  final focal = TextEditingController();
  final lens = TextEditingController();
  final _lensFocus = FocusNode();
  bool _lensOptionsVisible = false;
  final listScroll = ScrollController();
  final cameraSettings = CameraSettings();

  bool balanceOverlap = false, levelHorizon = false;
  MergeSettings mergeSettings = const MergeSettings(algorithm: MergeAlgorithm.consensus);
  DevelopmentSettings panoramaDevelopment = const DevelopmentSettings();
  bool calibrated = false, processing = false, busy = false;
  int tab = 0, projection = -1, stack = -1, method = 1, completed = 0, previewRevision = 0;
  int _formatFilter = 0;
  StitchSourceMode _stitchSource = StitchSourceMode.mergedAngles;
  String? stitchedOutputPath, root;
  List<String> projects = [];
  double progress = 0;
  ActivityLease? _activity;
  BackgroundRender? _protectedRender;
  final _angleThumbnails = RawThumbnailCache();
  int _batchIndex = 0, _batchTotal = 0;
  String? _batchAngle;

  double _batchProgress(double value) =>
      _batchTotal == 0 ? value : (_batchIndex + value) / _batchTotal;

  String _batchDetail(String detail) => _batchTotal == 0
      ? detail : '${_batchAngle ?? "Angle"} · ${_batchIndex + 1}/$_batchTotal · $detail';

  void updateBackgroundRender({String? detail, double? progress, bool force = false}) {
    final lease = _protectedRender;
    if (lease != null) unawaited(lease.update(
      detail: detail == null ? null : _batchDetail(detail),
      progress: progress == null ? null : _batchProgress(progress), force: force));
  }

  void _reportRenderProgress(double value) {
    final overall = _batchProgress(value);
    if (mounted && ((progress - overall).abs() >= .002 || overall == 1)) {
      setState(() => progress = overall);
    }
    _activity?.update(overall);
  }

  void _ensureRenderActive() {
    _protectedRender?.ensureActive();
    if (_activity?.cancellationRequested == true) {
      throw StateError('Processing cancelled. Completed checkpoints preserved.');
    }
  }
  bool taskFailed = false;
  String status = 'Ready. Select or create a project in Projects.';
  final stages = ['Register photos', 'Calibrate response', 'Merge / stitch', 'Write master', 'Generate preview'];

  static const List<String> _windowTitles = ['Projects', 'Import', 'Merge', 'Stitch', 'Export'];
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
    WidgetsBinding.instance.addObserver(this);
    _lensFocus.addListener(_onLensFocus);
    unawaited(_restoreLastWorkspace());
    lens.addListener(_geometryChanged);
    focal.addListener(_geometryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkChangelogAfterInit());
  }

  Future<void> _restoreLastWorkspace() async {
    if (!mounted) return;
    setState(() => busy = true);
    try {
      await refresh();
      final prefs = await SharedPreferences.getInstance();
      final path = prefs.getString(_lastWorkspaceKey);
      if (path != null && projects.contains(path) &&
          File('$path/workspace.json').existsSync() && mounted) {
        await restore(StudioWorkspace(Directory(path)));
        if (mounted && root != null && completed < 5) {
          setState(() => status = 'Interrupted project restored. Resume from checkpoint $completed of 5.');
        }
      }
    } catch (e) {
      DiagnosticLog.event('recovery', 'Restore failed: $e');
      if (mounted) setState(() => status = 'Could not restore last workspace. Open it from Projects.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      if (!busy && !restoring) unawaited(persist());
    }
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
    WidgetsBinding.instance.removeObserver(this);
    _lensFocus.removeListener(_onLensFocus);
    _lensFocus.dispose();
    listScroll.dispose();
    _angleThumbnails.dispose();
    focal.dispose();
    lens.dispose();
    super.dispose();
  }

  StudioWorkspace? workspace;
  bool restoring = false;

  Future<StudioWorkspace> ensureWorkspace() async {
    return workspace ??= StudioWorkspace(await (await directory()).createTemp('studio-'));
  }

  void _geometryChanged() {
    if (!mounted || restoring || busy) return;
    setState(() {
      if (stitchedOutputPath != null && File(stitchedOutputPath!).parent.parent.path == root) {
        root = null;
        completed = 0;
      }
      stitchedOutputPath = null;
    });
    persist();
  }

  Future<void> persist() async {
    final w = workspace;
    if (w == null || restoring) return;
    try {
      await w.save({
        'inputEditorVersion': 1,
        'photos': _importedPhotos.map(w.photo).toList(),
        'groups': [for (final g in _angleGroups) {
          'label': g.angleLabel, 'paths': g.photoPaths.map(w.relative).toList(),
          'project': w.relative(g.projectPath), 'note': g.note,
          'previous': w.relative(g.previousOutputPath),
          'settings': angleSettings(g).toJson(),
          'development': angleDevelopment(g).toJson(),
        }],
        'method': method, 'stack': stack, 'projection': projection, 'mergeSelectionVersion': 1,
        'calibrated': calibrated, 'lens': lens.text, 'focal': focal.text,
        'balance': balanceOverlap, 'level': levelHorizon,
        'mergeSettings': mergeSettings.toJson(), 'panoramaDevelopment': panoramaDevelopment.toJson(),
        'source': _stitchSource.index, 'active': w.relative(root),
        'panorama': w.relative(stitchedOutputPath),
        'tab': tab, 'stepProcessing': stepProcessing, 'lowStorage': lowStorage, 'formatFilter': _formatFilter,
      });
      if (workspace == w) {
        final prefs = await SharedPreferences.getInstance();
        if (workspace == w) await prefs.setString(_lastWorkspaceKey, w.folder.path);
      }
      if (mounted && !projects.contains(w.folder.path) && workspace == w) await refresh();
    } catch (error) {
      if (mounted) setState(() => status = 'Workspace save failed: $error');
    }
  }

  Future<void> restore(StudioWorkspace w) async {
    final data = await w.read();
    final photos = (data['photos'] as List).map(w.decodePhoto).toList();
    final groups = <AngleMergeGroup>[];
    String? resolve(dynamic value) => value == null ? null : w.resolve(value);
    for (final row in data['groups']) {
      final g = AngleMergeGroup(angleLabel: row['label'],
        photoPaths: (row['paths'] as List).cast<String>().map(w.resolve).toList());
      if (row['note'] is String && (row['note'] as String).startsWith('Failed:')) g.note = row['note'] as String;
      g.settings = MergeSettings.fromJson(row['settings'] ?? data['mergeSettings']);
      if (data['mergeSelectionVersion'] != 1 && data['stack'] is int && data['stack'] >= 0) {
        g.settings = g.settings!.copyWith(algorithm: MergeAlgorithm.fromStack(data['stack']));
      }
      g.development = DevelopmentSettings.fromJson(row['development'], legacyEv: g.settings!.outputEv);
      final previous = resolve(row['previous']);
      if (previous != null && File(previous).existsSync()) {
        g.previousOutputPath = previous;
        g.note = 'Settings changed. Merge again.';
      }
      final path = resolve(row['project']);
      if (path != null && await File('$path/project.txt').exists()) {
        g.projectPath = path;
        final savedDevelopment = DevelopmentSettings.read(path);
        if (savedDevelopment != null) g.development = savedDevelopment;
        final preview = '$path/preview/preview.png';
        final master = g.settings!.algorithm.isHdr ? 'panorama.hdr' : 'stack.png';
        g.merged = await Engine.completed(path) == 5 &&
          File(preview).existsSync() && File(preview).lengthSync() > 0 &&
          (savedDevelopment == null || await savedDevelopment.previewMatches(path)) &&
          File('$path/master/$master').existsSync() && File('$path/master/$master').lengthSync() > 0;
        if (g.merged) g.mergedOutputPath = preview;
        g.note = g.merged ? row['note'] : 'Incomplete. Retry to resume.';
      }
      groups.add(g);
    }
    var active = resolve(data['active']);
    if (active != null && !await File('$active/project.txt').exists()) active = null;
    final done = active == null ? 0 : await Engine.completed(active);
    var panorama = resolve(data['panorama']);
    // The final native checkpoint may have committed just before Android
    // stopped the process, before the UI saved its panorama reference.
    if (panorama == null && active != null && done == 5) {
      final fields = (await File('$active/project.txt').readAsString()).split(RegExp(r'\s+'));
      if (['HDRER2', 'HDRER4', 'HDRER5'].contains(fields.first) && fields.length >= 3) {
        final output = ['3', '4', '5', '6'].contains(fields[2]) ? 'panorama.png' : 'panorama.hdr';
        final master = '$active/master/$output';
        if (await File(master).exists() && await File(master).length() > 0) panorama = master;
      }
    }
    final restoredPanorama = panorama;
    final missing = photos.where((p) => !File(p.path).existsSync()).length;
    if (!mounted) return;
    _diagnosticsCache.clear();
    _angleThumbnails.clear();
    restoring = true;
    try {
      setState(() {
        workspace = w;
        _importedPhotos..clear()..addAll(photos);
        _angleGroups..clear()..addAll(groups);
        root = active;
        completed = done;
        stitchedOutputPath = restoredPanorama != null && File(restoredPanorama).existsSync() ? restoredPanorama : null;
        method = data['method']; stack = data['stack']; projection = data['projection'];
        mergeSettings = MergeSettings.fromJson(data['mergeSettings']);
        panoramaDevelopment = DevelopmentSettings.fromJson(data['panoramaDevelopment'], legacyEv: MergeSettings.fromJson({'outputEv': data['panoramaEv'] ?? mergeSettings.outputEv}).outputEv);
        balanceOverlap = data['balance'] == true; levelHorizon = data['level'] == true;
        calibrated = data['calibrated']; lens.text = data['lens']; focal.text = data['focal'];
        _stitchSource = StitchSourceMode.values[data['source']];
        final savedTab = data['tab'];
        tab = savedTab is int && savedTab >= 0 && savedTab < 5 ? savedTab : (groups.isEmpty ? 1 : 2);
        stepProcessing = data['stepProcessing'] == true;
        lowStorage = data['lowStorage'] == true;
        final savedFilter = data['formatFilter'];
        _formatFilter = savedFilter is int && savedFilter >= 0 && savedFilter <= 2 ? savedFilter : 0;
        var migrated = false;
        if (data['inputEditorVersion'] == null && missing == 0) {
          for (final photo in photos) {
            if (photo.rendition.nativeRecipe == const DevelopmentSettings().nativeRecipe) continue;
            invalidate(regroup: false, changed: photo.path);
            migrated = true;
          }
        }
        status = migrated ? 'Photo edits now apply to inputs. Merge affected angles again.'
            : missing == 0 ? 'Workspace restored.' : '$missing original(s) missing. Reimport before processing.';
      });
    } finally { restoring = false; }
  }

  final _diagnosticsCache = <String, Future<String>>{};

  File displayThumbnail(File preview) {
    final thumbnail = File('${preview.parent.path}/thumbnail.png');
    return thumbnail.existsSync() ? thumbnail : preview;
  }

  Future<void> evictPreview(String path) async {
    final preview = File('$path/preview/preview.png');
    final thumbnail = File('$path/preview/thumbnail.png');
    for (final file in [preview, thumbnail]) {
      await FileImage(file).evict();
      for (final width in [1000, 1600]) {
        await ResizeImage.resizeIfNeeded(width, null, FileImage(file)).evict();
      }
    }
    _diagnosticsCache.remove(path);
  }

  Widget quality(String path) => ExpansionTile(
    title: const Text('Processing diagnostics'),
    children: [FutureBuilder<String>(future: _diagnosticsCache.putIfAbsent(path, () => diagnostics(path)),builder: (context, result) =>
      SelectableText(result.hasError ? 'Diagnostics unavailable' :
        result.data == '' ? 'No measurements for this render.' : result.data ?? 'Reading measurements…'))],
  );

  Future<void> refresh() async {
    final d = await directory();
    final entries = await d.list(followLinks: false).where((e) => e is Directory && (File('${e.path}/project.txt').existsSync() || File('${e.path}/workspace.json').existsSync())).toList();
    if (mounted) { setState(() => projects = entries.map((e) => e.path).toList()..sort()); }

  }

  Future<void> task(Future<void> Function() action, {String label = 'Working', bool showLoading = true, bool protectRender = false}) async {
    if (busy) { return; }

    final thumbnailsIdle = _angleThumbnails.pause();
    setState(() { busy = true; progress = 0; taskFailed = false; });
    final activity = showLoading ? GlobalActivity.begin(label) : null;
    _activity = activity;
    final clock = Stopwatch()..start();
    DiagnosticLog.event('task', 'Started');
    DiagnosticLog.resources();
    final sampler = Timer.periodic(const Duration(seconds: 3), (_) => DiagnosticLog.resources());
    try {
      if (protectRender) {
        _protectedRender = await BackgroundRender.start(label, onInterrupted: (reason) {
          DiagnosticLog.event('background', reason);
          if (mounted) setState(() => status = reason);
          activity?.requestCancellation();
        });
        if (_protectedRender != null) {
          DiagnosticLog.event('background', 'Foreground processing started');
          if (mounted) setState(() => status = '$label · You can minimize HDRer.');
        }
      }
      await thumbnailsIdle;
      _ensureRenderActive();
      await action();
      DiagnosticLog.event('task', 'Returned normally');
      await HapticsHelper.success();
    } catch (e) {
      DiagnosticLog.event('task', 'Failed: $e');
      await HapticsHelper.error();
      if (mounted) { setState(() { status = _protectedRender?.interruptionReason ?? e.toString(); taskFailed = true; }); }

    } finally {
      sampler.cancel();
      DiagnosticLog.resources();
      DiagnosticLog.event('task', 'Finished in ${clock.elapsedMilliseconds} ms');
      try { await persist(); } finally {
        final lease = _protectedRender;
        _protectedRender = null;
        if (lease != null) {
          try { await lease.finish(); }
          catch (error) { DiagnosticLog.event('background', 'Service finish: $error'); }
        }
        activity?.close();
        _activity = null;
        if (mounted) { setState(() => busy = false); }
        _angleThumbnails.resume();
      }

    }
  }

  void _applyLensPreset(String preset) { lens.text = preset; setState(() {}); }

  void invalidate({bool regroup=true, String? changed}) {
    root=null;
    completed=0;
    stitchedOutputPath=null;
    if(regroup) {
      _angleGroups.clear();
      _angleThumbnails.clear();
    } else {
      for(final group in _angleGroups){
        if(changed != null && !group.photoPaths.contains(changed)) continue;
        group.merged=false;
        group.projectPath=null;
        group.mergedOutputPath=null;
        group.note='Settings changed. Merge again.';
      }
    }
  }

  void validateImport(List<String> files){
    final all=[..._importedPhotos.map((p)=>p.path),...files];
    if(all.toSet().length!=all.length) throw StateError('These photos are already imported.');
    if(all.any(supportedRawName) && !all.every(supportedRawName)){
      throw StateError('Use separate projects for RAW and JPEG/PNG.');
    }
  }

  Future<void> newProjectDraft() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await persist();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lastWorkspaceKey);
    if (!mounted) return;
    _angleThumbnails.clear();
    setState(() {
      workspace=null;
      projection=-1; calibrated=false; balanceOverlap=false; levelHorizon=false; mergeSettings=const MergeSettings(algorithm: MergeAlgorithm.consensus); panoramaDevelopment=const DevelopmentSettings(); lens.clear(); focal.clear();
      _stitchSource=StitchSourceMode.mergedAngles;
      method=1; _formatFilter=0; stack=-1; lowStorage=false; root = null; completed = 0; _importedPhotos.clear(); _angleGroups.clear(); stitchedOutputPath = null; tab = 1;
      status = 'New project draft created. Import or capture photos.';
    });
  }
  Future<void> importPhotos() => task(() async {
    final rawMode = _formatFilter == 1;
    if (rawMode && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');

    final allowedExts = switch (_formatFilter) {
      1 => rawExtensions.toList(),
      2 => ['jpg', 'jpeg', 'png'],
      _ => ['jpg', 'jpeg', 'png', ...rawExtensions],
    };
    final picked = await FilePicker.platform.pickFiles(allowMultiple:true,type:FileType.custom,allowedExtensions:allowedExts);
    if (picked == null) { return; }

    var paths = picked.files.map((f) => f.path).whereType<String>().toList();
    if (paths.length != picked.files.length) { throw StateError('Some selected files could not be read.'); }

    final remainingTotal = 64 - _importedPhotos.length;
    if (paths.isEmpty || paths.length > remainingTotal) { throw StateError('Select between 1 and $remainingTotal photos (64 max total).'); }

    validateImport(paths);
    final hasAnyRaw = paths.any(supportedRawName);
    if (hasAnyRaw && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    paths = await (await ensureWorkspace()).copySources(paths);
    if(!mounted) return;
    setState(() {
      invalidate();
      method = hasAnyRaw ? 2 : 1;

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
  }, label: 'Importing photos');

  Future<void> captureFromCamera({bool saved = false}) => task(() async {
    final remaining = 64 - _importedPhotos.length;
    if (remaining < 1) { throw StateError('Maximum photo capacity (64) reached.'); }

    FocusManager.instance.primaryFocus?.unfocus();
    final paths = await Navigator.of(context).push<List<String>>(MaterialPageRoute(
      fullscreenDialog: !saved,
      builder: (_) => saved ? SavedCaptures(capacity: remaining) : ProCamera(settings: cameraSettings, stack: stack >= 0, remaining: remaining,
        requiredFormat: _importedPhotos.isNotEmpty ? (_importedPhotos.any((p) => supportedRawName(p.path)) ? 'dng' : 'jpg') : (!Engine.hasRaw() ? 'jpg' : null)),
    ));
    if (!mounted || paths == null || paths.isEmpty) { return; }

    validateImport(paths);
    final isRaw = paths.any(supportedRawName);
    if (isRaw && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    final angle=nextAngle(_importedPhotos);
    final copies=await GlobalActivity.track('Importing camera originals', () async => (await ensureWorkspace()).copySources(paths));
    if(!mounted)return;
    setState(() {
      invalidate();
      method=isRaw ? 2 : 1;
      for(final path in copies) {
        _importedPhotos.add(ImportedPhotoItem(path:path,angleLabel:angle,
          exposureLabel:'From metadata'));
      }
      status = 'Added ${paths.length} ${isRaw ? 'RAW' : 'JPEG'} photo(s) from ${saved ? 'Saved captures' : 'Camera'}.';
    });
  }, label: 'Camera import', showLoading: false);

  void _removePhoto(int index) {
    setState(() {
      invalidate();
      _importedPhotos.removeAt(index);
      status = 'Removed photo. ${_importedPhotos.length} photo(s) remaining.';
    });
    persist();
  }

  Future<void> _viewPhoto(ImportedPhotoItem photo) async {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      await _angleThumbnails.pause();
      if (!mounted || busy) return;
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PhotoViewScreen(photo: photo)));
    } finally {
      _angleThumbnails.resume();
    }
  }

  List<ImportedPhotoItem> _anglePhotos(AngleMergeGroup group) {
    final byPath = {for (final photo in _importedPhotos) photo.path: photo};
    return [
      for (final path in group.photoPaths)
        byPath[path] ?? ImportedPhotoItem(path: path, angleLabel: group.angleLabel,
          exposureLabel: 'From metadata'),
    ];
  }

  Future<void> _batchEdit() async {
    final changes = await batchPresets(context, _importedPhotos);
    if (!mounted || busy || changes == null) return;
    final original = <int,ImportedPhotoItem>{};
    final owner = workspace;
    setState(() {
      for (final e in changes.entries) {
        final photo = _importedPhotos[e.key];
        if (photo.path != e.value.path || photo.editRow == e.value.editRow) continue;
        original[e.key] = photo;
        _importedPhotos[e.key] = e.value;
        invalidate(regroup:false,changed:photo.path);
      }
    });
    if (original.isEmpty) return;
    await persist();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Edited ${original.length} photos. Merge affected angles again.'),
      duration: const Duration(seconds:10),
      action: SnackBarAction(label:'Undo',onPressed:() {
        if(!mounted || busy || owner!=workspace) return;
        setState(() {
          for(final e in original.entries) {
            if(e.key>=_importedPhotos.length || !identical(_importedPhotos[e.key],changes[e.key]))continue;
            _importedPhotos[e.key]=e.value;
            invalidate(regroup:false,changed:e.value.path);
          }
        });
        unawaited(persist());
      })));
  }

  Future<void> _developPhoto(int index) async {
    if (busy) return;
    final photo = _importedPhotos[index];
    final result = await showDevelop(context, photo.fileName, photo.rendition, photo: photo.path, base: photo.adjustments);
    if (!mounted || result == null) return;
    final updated = photo.withAdjustments(result.base!)..rendition = result.settings;
    if (updated.editRow != photo.editRow) {
      setState(() {
        invalidate(regroup: false, changed: photo.path);
        _importedPhotos[index] = updated;
        status = 'Saved edits for ${photo.fileName}. They apply on the next merge.';
      });
      await persist();
    }
    if (!mounted || !result.export) return;
    final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Save edited PNG');
    if (!mounted || folder == null) return;
    await task(() async {
      final name = photo.fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
      final output = File('$folder/$name-edited-${DateTime.now().millisecondsSinceEpoch}.png');
      final scratch = await Directory.systemTemp.createTemp('hdrer-edit-');
      try {
        final rendered = File('${scratch.path}/export.png');
        updateBackgroundRender(detail: 'Rendering 16-bit PNG', force: true);
        await Engine.editor(photo.path, rendered.path, 'input ${updated.editRow}',
          supportedRawName(photo.path) ? 2 : 1, 0, 0);
        _ensureRenderActive();
        await output.create(exclusive: true);
        try { await rendered.openRead().pipe(output.openWrite()); }
        catch (_) { await output.delete(); rethrow; }
        if (mounted) setState(() => status = 'Saved ${output.path}');
      } finally {
        await scratch.delete(recursive: true);
      }
    }, label: 'Exporting edited photo', protectRender: true);
  }

  Future<void> analyzeImported() => task(() async {
    final draft=_importedPhotos.map((p)=>p.copy()).toList();
    final message=await detectGroups(draft);
    if(!mounted) return;
    setState((){
      invalidate();
      _importedPhotos..clear()..addAll(draft);
      status=message;
    });
  }, label: 'Analyzing photos', protectRender: true);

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
            final previousGroups = List.of(_angleGroups);
            final nextGroups = organizedGroups(organized);
            for (final group in nextGroups) {
              for (final old in previousGroups) {
                if (old.angleLabel == group.angleLabel && old.photoPaths.length == group.photoPaths.length &&
                    old.photoPaths.toSet().containsAll(group.photoPaths)) {
                  group.settings = angleSettings(old); group.development = angleDevelopment(old); break;
                }
              }
            }
            invalidate();
            _angleGroups.addAll(nextGroups);
            tab = 2;
            status = 'Organized ${_importedPhotos.length} photo(s) across ${_angleGroups.length} angle(s). Ready in HDR Merge.';
          });
          await persist();
        },
      ),
    ));
  }
  bool stepProcessing = false;
  bool lowStorage = false;
  static const checkpointNames = [
    'Register / align', 'Calibrate response', 'Merge / stitch',
    'Write master', 'Generate preview',
  ];

  Future<void> requestCancel() async {
    final path = root;
    if (_batchTotal > 0) {
      _activity?.requestCancellation();
      if (mounted) setState(() => status = 'Cancellation requested. Completed angles will be kept.');
    }
    if (path == null || !processing) return;
    Engine.cancelRun(path);
    try {
      await File('$path/.flutter-cancel').writeAsString('cancel');
      if (mounted && processing && root == path) {
        _activity?.requestCancellation();
        setState(() => status = 'Cancellation requested. Waiting for the engine.');
      }
    } catch (error) {
      if (mounted) setState(() => status = 'Cannot request cancellation: $error');
    }
  }

  Future<void> checkStorage(String path, int done, int through) async {
    late final int estimated, free;
    try {
      final candidate = await estimateProjectStorage(path, done, through);
      if (candidate == null || candidate == 0) return;
      estimated = candidate;
      free = (await Engine.storageUsage(path)).first;
    } catch (error) {
      DiagnosticLog.event('storage', 'Estimate unavailable: $error');
      return; // Native allocation guards still apply.
    }
    final detail = 'Estimated extra space: ${resourceSize(estimated)} · Free: ${resourceSize(free)}';
    DiagnosticLog.event('storage', detail);
    if (!mounted) return;
    setState(() => status = detail);
    _activity?.describe(detail);
    updateBackgroundRender(detail: estimated > free ? 'Waiting for storage confirmation' : detail, force: true);
    if (estimated > free) {
      final proceed = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('Low storage'), scrollable: true,
          content: Text('$detail. Actual panorama size is known only after alignment. Clear render cache or free storage before continuing.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton.tonal(onPressed: () => Navigator.pop(context, true), child: const Text('Try anyway')),
          ]));
      if (proceed != true) throw StateError('Render not started. $detail.');
    }
  }

  Future<void> render(String path,{required bool hdr, bool direct=false,
      bool panorama=false, AngleMergeGroup? group, int? through, bool rerun=false}) async {
    _ensureRenderActive();
    final flag=File('$path/.flutter-cancel');
    if(await flag.exists()) await flag.delete();
    await _protectedRender?.bindProject(path);
    if(!rerun) await checkStorage(path, await Engine.completed(path), through ?? 4);
    _ensureRenderActive();
    if(!mounted) return;
    setState((){
      root=path;
      if(panorama) stitchedOutputPath=null;
      processing=true;
      completed=0;
      if(group!=null){
        if (group.mergedOutputPath != null && group.projectPath != path) {
          group.previousOutputPath = group.mergedOutputPath;
        }
        group.projectPath=path;
        group.merged=false;
        group.mergedOutputPath=null;
        group.note='Processing';
      }
    });
    try {
      await persist();
      final project = await File('$path/project.txt').readAsString();
      final kind = project.split(' ')[2];
      final isRaw = ['2', '4', '6'].contains(kind);
      final pipeline = StagePipeline(path, isPanorama: panorama, isRaw: isRaw);
      var checkedRerun = !rerun;
      Future<void> runVerbose(String projectRoot, int stage, void Function(double) report) async {
        if (!checkedRerun) {
          await checkStorage(projectRoot, stage, through ?? 4);
          checkedRerun = true;
        }
        _ensureRenderActive();
        final name = checkpointNames[stage];
        updateBackgroundRender(detail: 'Checkpoint ${stage + 1}/5 · $name', progress: stage / 5, force: true);
        _activity?.beginStage(stage + 1, checkpointNames.length, _batchDetail(name));
        DiagnosticLog.event('processing', 'Checkpoint ${stage + 1}/5: $name');
        await persist();
        DiagnosticLog.resources();
        await Engine.run(projectRoot, stage, (p) {
          report(p);
          updateBackgroundRender(progress: (stage + p) / 5);
        }, onDetail: (message) {
          _activity?.describe(message);
          updateBackgroundRender(detail: 'Checkpoint ${stage + 1}/5 · $message');
          DiagnosticLog.event('processing', message);
        });
        DiagnosticLog.resources();
        DiagnosticLog.event('processing', 'Checkpoint ${stage + 1}/5 returned');
        await persist();
      }
      if (through != null) {
        if (rerun) { pipeline.invalidateCheckpoint(through); }
        await pipeline.runCheckpoint(through, _reportRenderProgress, run: runVerbose);
        final done = await Engine.completed(path);
        if (done < 5) {
          if (mounted) {
            setState(() {
            completed = done;
            status = '${checkpointNames[done - 1]} completed.';
            if (group != null) group.note = 'Checkpoint $done of 5 completed.';
          });
          }
          return;
        }
      }
      final preview=await finishRender(path,_reportRenderProgress,
        hdr:hdr,direct:direct,pipeline:pipeline,run:runVerbose);
      await evictPreview(path);
      var cacheMessage = '';
      if (lowStorage) {
        try {
          await Engine.compact(path);
          cacheMessage = ' Alignment cache cleared.';
        } catch (e) {
          cacheMessage = ' Alignment cache retained.';
          DiagnosticLog.event('storage', 'Cache cleanup failed: $e');
        }
      }
      if(!mounted)return;
      setState((){
        completed=5;
        previewRevision++;
        if(group!=null){
          group.merged=true;
          group.mergedOutputPath=preview;
          group.note='${group.photoPaths.length} frames · ${hdr?"HDR":"Composite"}';
        } else if(panorama) {
          stitchedOutputPath=direct?'$path/master/panorama.png':'$path/master/panorama.hdr';
        }
        status=(group==null?'Render completed.':'Merged ${group.angleLabel}.')+cacheMessage;
      });
    } catch (_) {
      final done = await Engine.completed(path).catchError((Object _) => 0);
      if(mounted) setState(() => completed = done);
      rethrow;
    } finally {
      if(mounted) { setState((){
        processing=false;
        if(group!=null && !group.merged && through == null)group.note='Incomplete. Retry to resume.';
      }); }
      if(await flag.exists()) await flag.delete();
      await refresh();
    }
  }

  MergeSettings angleSettings(AngleMergeGroup group) => group.settings ??
      (stack < 0 ? mergeSettings : mergeSettings.copyWith(algorithm: MergeAlgorithm.fromStack(stack)));

  Future<bool> tuneMerge({required int angleIndex}) async {
    if (busy) return false;
    final group = _angleGroups[angleIndex];
    final initial = angleSettings(group);
    final draft = await showMergeSettings(context, initial,
      title: '${group.angleLabel} · Merge settings', remerge: true);
    if (!mounted || draft == null || draft.renderKey == initial.renderKey) return false;
    setState(() {
      final previousProject = group.projectPath;
      final previousPanorama = stitchedOutputPath;
      group.development ??= angleDevelopment(group);
      group.settings = draft;
      if (group.mergedOutputPath != null) group.previousOutputPath = group.mergedOutputPath;
      if (root == previousProject || (previousPanorama != null && root == File(previousPanorama).parent.parent.path)) {
        root = null; completed = 0;
      }
      group.merged = false;
      group.projectPath = null;
      group.mergedOutputPath = null;
      group.note = 'Settings changed. Merge again.';
      // Other angles stay valid, but the panorama must be rebuilt.
      stitchedOutputPath = null;
      status = '${group.angleLabel} settings updated.';
    });
    await persist();
    if (mounted) await mergeAngleGroup(angleIndex);
    return true;
  }

  DevelopmentSettings angleDevelopment(AngleMergeGroup group) =>
      group.development ?? DevelopmentSettings(ev: angleSettings(group).outputEv);

  /// Only invalidate the derived preview checkpoint, never the scene-linear master.
  Future<void> prepareDevelopment(String path, DevelopmentSettings settings) async {
    await settings.write(path);
    if (await Engine.completed(path) == 5 && !await settings.previewMatches(path)) {
      await Engine.reset(path, 4);
    }
  }

  Future<void> refreshDevelopment(String path, DevelopmentSettings settings, {AngleMergeGroup? group}) async {
    await task(() async {
      final flag = File('$path/.flutter-cancel');
      if (await flag.exists()) await flag.delete();
      await _protectedRender?.bindProject(path);
      try {
        await prepareDevelopment(path, settings);
        if (await Engine.completed(path) == 4) {
          _protectedRender?.ensureActive();
          _activity?.beginStage(5, 5, 'Develop preview');
          updateBackgroundRender(detail: 'Develop preview', progress: 0, force: true);
          await Engine.run(path, 4, (p) {
            _activity?.update(p);
            updateBackgroundRender(progress: p);
          }, onDetail: (message) {
            _activity?.describe(message);
            updateBackgroundRender(detail: message);
            DiagnosticLog.event('processing', message);
          });
        }
        if (await Engine.completed(path) != 5) throw StateError('Finish the master before developing its preview.');
        await evictPreview(path);
        if (mounted) {
          setState(() {
          if (path == root) completed = 5;
          if (group != null) {
            group.merged = true;
            group.mergedOutputPath = '$path/preview/preview.png';
          }
          previewRevision++;
          status = 'Development applied. Linear master unchanged.';
        });
        }
      } catch (_) {
        final done = await Engine.completed(path).catchError((Object _) => 0);
        if (mounted) {
          setState(() {
          if (path == root) completed = done;
          if (group != null && done < 5) {
            group.merged = false;
            group.mergedOutputPath = null;
            group.note = 'Preview incomplete. Resume to retry.';
          }
        });
        }
        rethrow;
      } finally {
        if (await flag.exists()) await flag.delete();
      }
    }, label: 'Developing image', protectRender: true);
  }

  Future<void> developAngle(int index) async {
    if (busy) return;
    final group = _angleGroups[index];
    final prior = angleSettings(group);
    final draft = await showDevelop(context, group.angleLabel, angleDevelopment(group),
      scope: 'angle:${workspace?.folder.path}:${group.angleLabel}:${group.photoPaths.join("|")}',
      project: group.merged ? group.projectPath : null, radianceEv: prior.radianceEv);
    if (!mounted || draft == null) return;
    final changedGain = draft.radianceEv != prior.radianceEv;
    final changedDisplay = draft.settings.nativeRecipe != angleDevelopment(group).nativeRecipe;
    if (!changedGain && !changedDisplay && !draft.export) return;
    final path = group.projectPath;
    final wasMerged = group.merged;
    setState(() {
      group.development = draft.settings;
      if (changedGain) {
        group.settings = prior.copyWith(radianceEv: draft.radianceEv);
        if (group.mergedOutputPath != null) group.previousOutputPath = group.mergedOutputPath;
        if (root == path || (stitchedOutputPath != null && root == File(stitchedOutputPath!).parent.parent.path)) {
          root = null; completed = 0;
        }
        group.projectPath = null; group.merged = false; group.mergedOutputPath = null;
        group.note = 'Radiance changed. Merge again.';
        stitchedOutputPath = null;
      }
    });
    await persist();
    if (!mounted) return;
    if (changedGain && wasMerged) {
      await mergeAngleGroup(index);
    } else if (!changedGain && wasMerged && path != null) {
      await refreshDevelopment(path, draft.settings, group: group);
    }
    if (mounted && draft.export && !taskFailed && group.merged && group.projectPath != null) {
      await exportDeveloped(group.projectPath!, draft.settings, group.angleLabel);
    }
  }

  Future<void> tunePanorama() async {
    if (busy) return;
    final path = stitchedOutputPath == null ? null : File(stitchedOutputPath!).parent.parent.path;
    final draft = await showDevelop(context, 'Panorama', panoramaDevelopment, project: path, scope: 'panorama:${workspace?.folder.path}:$path');
    if (!mounted || draft == null || (!draft.export &&
        draft.settings.nativeRecipe == panoramaDevelopment.nativeRecipe)) return;
    setState(() => panoramaDevelopment = draft.settings);
    await persist();
    if (mounted && path != null) {
      await refreshDevelopment(path, draft.settings);
      if (mounted && draft.export && !taskFailed) await exportDeveloped(path, draft.settings, 'Panorama');
    }
  }

  Future<void> developActive() async {
    if (busy || root == null) return;
    final path = root!;
    final index = _angleGroups.indexWhere((g) => g.projectPath == path);
    if (index >= 0) { await developAngle(index); return; }
    if (stitchedOutputPath != null && File(stitchedOutputPath!).parent.parent.path == path) {
      await tunePanorama(); return;
    }
    final draft = await showDevelop(context, 'Current result', DevelopmentSettings.readOrLegacy(path), project: path);
    if (mounted && draft != null) {
      await refreshDevelopment(path, draft.settings);
      if (mounted && draft.export && !taskFailed) await exportDeveloped(path, draft.settings, 'Result');
    }
  }

  Future<void> chooseDevelop() async {
    if (busy) return;
    final selection = await showDialog<String>(context: context, builder: (c) => SimpleDialog(
      title: const Text('Develop · Select scope'),
      children: [
        for (var i = 0; i < _importedPhotos.length; i++)
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'photo:$i'),
            child: Text('Photo ${i+1} · ${_importedPhotos[i].fileName}', maxLines: 1, overflow: TextOverflow.ellipsis)),
        for (var i = 0; i < _angleGroups.length; i++)
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'angle:$i'), child: Text(_angleGroups[i].angleLabel)),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, 'panorama'), child: const Text('Panorama')),
        if (root != null && completed >= 4 && _angleGroups.every((g) => g.projectPath != root) && stitchedOutputPath == null)
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'active'), child: const Text('Current result')),
      ],
    ));
    if (!mounted || selection == null) return;
    if (selection == 'panorama') { await tunePanorama(); }
    else if (selection == 'active') { await developActive(); }
    else {
      final index = int.parse(selection.split(':').last);
      if (selection.startsWith('photo:')) { await _developPhoto(index); }
      else { await developAngle(index); }
    }
  }

  Future<void> openAngleViewer(int index, {bool compare = false}) async {
    while (mounted && index < _angleGroups.length) {
      final group = _angleGroups[index];
      final output = group.mergedOutputPath;
      if (output == null || !File(output).existsSync()) return;
      if (!mounted) return;
      final tune = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ResultViewer(path: output, title: group.angleLabel,
          originals: List.of(group.photoPaths), previousPath: group.previousOutputPath,
          canTune: !busy, initialCompare: compare)));
      if (tune != true || !mounted) return;
      compare = true;
      await developAngle(index);
    }
  }

  Future<void> openPanoramaViewer() async {
    while (mounted && stitchedOutputPath != null) {
      final preview = '${File(stitchedOutputPath!).parent.parent.path}/preview/preview.png';
      if (!File(preview).existsSync()) return;
      if (!mounted) return;
      final develop = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ResultViewer(path: preview, title: 'Panorama', canTune: !busy,
          originals: _angleGroups.expand((g) => g.photoPaths).toList(),
          intermediates: _angleGroups.map((g) => g.mergedOutputPath).whereType<String>().where((p) => File(p).existsSync()).toList())));
      if (!mounted || develop != true) return;
      await tunePanorama();
    }
  }

  Future<void> _mergeAngle(AngleMergeGroup group, {int? through}) async {
    try {
      _ensureRenderActive();
      final settings = angleSettings(group).copyWith(outputEv: 0);
      final plan = RenderPlan([group.photoPaths], _importedPhotos,
        method: method, stack: settings.algorithm.stackMode, settings: settings);
      final path = await plan.cached((await ensureWorkspace()).folder);
      await prepareDevelopment(path, angleDevelopment(group));
      await render(path, hdr: plan.stack < 0, group: group, through: through);
    } catch (e) {
      if (mounted) setState(() => group.note = 'Failed: $e');
      rethrow;
    }
  }

  Future<void> mergeAngleGroup(int index) => task(
    () => _mergeAngle(_angleGroups[index], through: stepProcessing ? 0 : null),
    label: 'Merging angle', protectRender: true);

  Future<void> mergeAllAngles() async {
    if (busy || stepProcessing || !_angleGroups.any((g) => !g.merged)) return;
    await task(() async {
      try {
        final count = await mergePendingAngles(_angleGroups,
          cancelled: () => _activity?.cancellationRequested == true,
          merge: (group, index, total) async {
            if (!mounted) throw StateError('Studio unavailable. Resume merge all.');
            setState(() {
              _batchIndex = index;
              _batchTotal = total;
              _batchAngle = group.angleLabel;
              status = 'Merging ${group.angleLabel} (${index + 1} of $total)';
            });
            updateBackgroundRender(detail: 'Preparing angle', progress: 0, force: true);
            _activity?.describe(_batchDetail('Preparing angle'));
            await _mergeAngle(group);
            await persist();
            updateBackgroundRender(detail: 'Angle complete', progress: 1, force: true);
            _reportRenderProgress(1);
          },
        );
        if (mounted) setState(() => status = 'Merge all completed · $count angle(s).');
      } finally {
        if (mounted) {
          setState(() { _batchIndex = 0; _batchTotal = 0; _batchAngle = null; });
        }
      }
    }, label: 'Merging all angles', protectRender: true);
  }

  Future<void> runStitch({required StitchSourceMode sourceMode}) => task(() async {
    if(sourceMode==StitchSourceMode.singlePhotos){
      final singles=[for(final p in _importedPhotos) if(p.angleLabel!=excluded) [p.path]];
      if(singles.length<2 || singles.length>16) throw StateError('Select 2–16 views. Excluded photos are skipped.');
      final plan=RenderPlan(singles,_importedPhotos,method:method==2?4:3,
        projection:projection,calibrated:calibrated,lens:lens.text,focal:focal.text,balance:balanceOverlap,level:levelHorizon);
      final path = await plan.cached((await ensureWorkspace()).folder);
      await prepareDevelopment(path, panoramaDevelopment);
      await render(path,hdr:false,direct:true,panorama:true,through:stepProcessing?0:null);
      return;
    }
    if(sourceMode==StitchSourceMode.mergedAngles &&
        (_angleGroups.isEmpty || _angleGroups.any((g)=>!g.merged))){
      throw StateError('Finish every angle first or select organized originals.');
    }
    final groups=organizedGroups(_importedPhotos);
    for (final group in groups) {
      for (final saved in _angleGroups) {
        if (saved.angleLabel == group.angleLabel && saved.photoPaths.length == group.photoPaths.length &&
            saved.photoPaths.toSet().containsAll(group.photoPaths)) {
          group.settings = angleSettings(saved); break;
        }
      }
    }
    if(groups.length<2) throw StateError('Stitch needs at least two organized angles. Use Merge for one angle.');
    final choices=groups.map(angleSettings).toList();
    final hdr=choices.every((a)=>a.algorithm.isHdr);
    if(!hdr && choices.any((a)=>a.algorithm.isHdr)) throw StateError('Choose HDR for every angle or composite modes for every angle. Mixed radiance and display composites cannot be stitched as HDR.');
    final plan=RenderPlan(groups.map((g)=>g.photoPaths).toList(),_importedPhotos,
      method:hdr?method:(method==2?6:5),projection:projection,calibrated:calibrated,lens:lens.text,focal:focal.text,balance:balanceOverlap,level:levelHorizon,settings:mergeSettings.copyWith(outputEv: 0),
      angleSettings:choices);
    final path = await plan.cached((await ensureWorkspace()).folder);
    await prepareDevelopment(path, panoramaDevelopment);
    await render(path,hdr:hdr,direct:!hdr,panorama:true,through:stepProcessing?0:null);
  }, label: 'Stitching panorama', protectRender: true);

  Future<void> resume({int? through, bool rerun=false}) => task(() async {
    final path=root!;
    final data=await File('$path/project.txt').readAsString();
    final direct=['3','4','5','6'].contains(data.split(' ')[2]);
    AngleMergeGroup? group;
    for (final g in _angleGroups) {
      if (g.projectPath == path) { group = g; break; }
    }
    if (group != null) {
      await prepareDevelopment(path, angleDevelopment(group));
    } else if (workspace != null && RegExp(r'^HDRER[245] ').hasMatch(data)) {
      await prepareDevelopment(path, panoramaDevelopment);
    }
    await render(path,hdr:!data.startsWith('HDRER3 ')&&!direct,direct:direct,
      panorama:RegExp(r'^HDRER[245] ').hasMatch(data),
      group:group, through:through,rerun:rerun);
  }, label: 'Processing project', protectRender: true);

  Future<void> _rerunCheckpoint(int checkpoint) async {
    final yes = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('Rerun checkpoint?'),
        content: const Text('This replaces generated results from this checkpoint onward. Original photos are preserved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Rerun')),
        ]));
    if (yes == true && mounted) {
      await resume(through:checkpoint,rerun:true);
    }
  }

  Widget _checkpointControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SwitchListTile(title: const Text('Low-storage mode'),
        subtitle: const Text('Clear alignment pixels after a successful render. Rerendering may require realignment. Originals and results remain.'),
        value: lowStorage,
        onChanged: busy ? null : (v) { setState(() => lowStorage = v); unawaited(persist()); }),
      SwitchListTile(title: const Text('Process one checkpoint at a time'),
        subtitle: const Text('Start with registration; then run the remaining steps individually.'),
        value: stepProcessing,
        onChanged: busy ? null : (v) => setState(() => stepProcessing = v)),
      if (root != null && !processing) ...[
        for (var i=0; i<checkpointNames.length; i++)
          ListTile(
            dense: true,
            leading: Icon(i<completed?Icons.check_circle_outline:Icons.radio_button_unchecked),
            title: Text(checkpointNames[i]),
            trailing: TextButton(
              onPressed: busy ? null : i<completed ? () => _rerunCheckpoint(i)
                  : i==completed ? () => resume(through:i) : null,
              child: Text(i<completed?'Rerun':'Run'),
            ),
          ),
        if(completed<5)
          OutlinedButton(onPressed:busy?null:()=>resume(),child:const Text('Resume all')),
      ],
    ],
  );

  bool cropExport = false;
  OutputSpace outputSpace = OutputSpace.srgb;
  OutputTransfer outputTransfer = OutputTransfer.srgb;
  String? outputLut, outputIcc;

  Future<void> exportDeveloped(String path, DevelopmentSettings settings, String label) async {
    if (!mounted || busy) return;
    if (!await settings.previewMatches(path)) {
      if (mounted) setState(() {status = 'Developed result is not ready. Retry Apply before exporting.'; taskFailed = true;});
      return;
    }
    if (!mounted) return;
    final format = await showDialog<int>(context: context, builder: (c) => SimpleDialog(
      title: const Text('Export edited image'),
      children: [
        SimpleDialogOption(onPressed:()=>Navigator.pop(c,0),child:const Text('PNG · 16-bit sRGB')),
        SimpleDialogOption(onPressed:()=>Navigator.pop(c,1),child:const Text('TIFF · 16-bit, current output color settings')),
      ],
    ));
    if (!mounted || format == null) return;
    final stem = '${label.replaceAll(RegExp(r"[^a-zA-Z0-9_-]"), "-")}-edited-${DateTime.now().millisecondsSinceEpoch}';
    if (format == 0) {
      await exportFile('preview/preview.png', project:path, targetName:'$stem.png');
    } else {
      await exportQuality(1, project:path, targetName:'$stem.tiff');
    }
  }

  Future<void> exportQuality(int format, {String? project, String? targetName}) => task(() async {
    final path = project ?? root;
    if(path == null) throw StateError('No active result.');
    final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Choose export folder');
    if(folder == null) return;
    final target = File('$folder/${targetName ?? (format == 0 ? "linear.exr" : format == 2 ? "linear-half.exr" : format == 3 ? "ultra-hdr.jpg" : "image16.tiff")}');
    if(await target.exists()) throw StateError('Destination exists. Choose another folder.');
    final scratch = await Directory.systemTemp.createTemp('hdrer-export-');
    try {
      final file = File('${scratch.path}/export');
      DiagnosticLog.event('export', 'High bit depth format=$format crop=$cropExport');
      final exr = format == 0 || format == 2;
      final ultraHdr = format == 3;
      await Engine.exportColor(path, file.path, format, cropExport, outputSpace,
        exr ? OutputTransfer.linear : outputIcc != null ? OutputTransfer.srgb : outputTransfer,
        exr ? ToneOperator.reinhard : DevelopmentSettings.readOrLegacy(path).tone,
        0, (exr || ultraHdr) ? null : outputLut, (exr || ultraHdr) ? null : outputIcc);
      await target.create(exclusive: true);
      try { await file.openRead().pipe(target.openWrite()); }
      catch (_) { await target.delete(); rethrow; }
      DiagnosticLog.event('export', 'Saved ${await target.length()} bytes');
      if(mounted) setState(() => status = 'Exported ${target.path}');
    } finally { await scratch.delete(recursive:true); }
  }, label: 'Exporting image', protectRender: true);

  Future<void> exportFile(String name, {String? project, String? targetName}) => task(() async {
    final path = project ?? root;
    if (path == null) { throw StateError('Open or run a project first.'); }

    final source = File('$path/$name');
    if (!await source.exists()) throw StateError('Generate this output first.');
    final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Choose export folder');
    if (folder == null) { return; }

    final target = File('$folder/${targetName ?? name.split('/').last}');
    if (await target.exists()) throw StateError('Destination exists. Choose another folder.');
    await target.create(exclusive: true);
    try { await source.openRead().pipe(target.openWrite()); } catch (_) { await target.delete(); rethrow; }
    if (mounted) setState(() => status = 'Exported to ${target.path}');
  }, label: 'Exporting file');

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
      if(workspace?.folder.path==path)await persist();
      await candidate.delete(recursive: true);
      if(workspace?.folder.path==path){
        await (await SharedPreferences.getInstance()).remove(_lastWorkspaceKey);
        workspace=null;
        invalidate();
        _importedPhotos.clear();
      }
      if (mounted) { setState(() { if (root == path) { root = null; completed = 0; stitchedOutputPath = null; }
        for(final g in _angleGroups.where((g)=>g.projectPath==path)){
          g.merged=false; g.mergedOutputPath=null; g.projectPath=null; g.note='Ready for merge';
        } status = 'Project deleted.'; }); }
      await refresh();
    });
  }

  Future<void> open(String path) => task(() async {
    await persist();
    if(await File('$path/workspace.json').exists()){
      await restore(StudioWorkspace(Directory(path)));
      return;
    }
    final n = await Engine.completed(path);
    await (await SharedPreferences.getInstance()).remove(_lastWorkspaceKey);
    workspace=null;
    if (mounted) setState(() { invalidate(); _importedPhotos.clear(); root = path; completed = n; tab = n==5?4:2; status = 'Project opened.'; });
  }, label: 'Opening project');

  void _selectWindow(int next) {
    if (next == tab) {
      if (listScroll.hasClients && listScroll.offset > 0) {
        listScroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
      }
      return;
    }
    HapticsHelper.light();
    setState(() => tab = next);
    unawaited(persist());
  }
  Future<void> manageStorage(String path) async {
    if (busy) return;
    final usage = Engine.storageUsage(path);
    final clear = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('Project storage'), scrollable: true,
        content: FutureBuilder<List<int>>(future: usage, builder: (context, snapshot) {
          if (snapshot.hasError) return const Text('Cannot read storage usage.');
          final bytes = snapshot.data;
          if (bytes == null) return const LinearProgressIndicator();
          final total = bytes.skip(1).fold<int>(0, (a, b) => a + b);
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Total files: ${resourceSize(total)}'),
            Text('Original sources: ${resourceSize(bytes[1])}'),
            Text('Additional project inputs: ${resourceSize(bytes[2])}'),
            Text('Alignment cache: ${resourceSize(bytes[3])}'),
            Text('Results and other files: ${resourceSize(bytes[4])}'),
            Text('Free on device: ${resourceSize(bytes[0])}'),
            const SizedBox(height: 12),
            const Text('Clear cache removes alignment pixels from completed renders only. Originals, settings, merged radiance, master and preview stay. A future merge may need realignment.'),
          ]);
        }),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Close')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear render cache')),
        ]));
    if (clear != true || !mounted) return;
    await task(() async {
      final before = await Engine.storageUsage(path);
      final dir = Directory(path);
      var candidates = <Directory>[];
      if (await File('$path/project.txt').exists()) {
        candidates = [dir];
      } else {
        await for (final entry in dir.list(followLinks: false)) {
          if (entry is Directory && entry.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('project-') &&
              await File('${entry.path}/project.txt').exists()) candidates.add(entry);
        }
      }
      var cleared = 0, failed = 0;
      for (final candidate in candidates) {
        if (!await File('${candidate.path}/preview/done').exists()) continue;
        try {
          await Engine.compact(candidate.path);
          cleared++;
        } catch (error) {
          failed++;
          DiagnosticLog.event('storage', 'Cache retained: $error');
        }
      }
      final after = await Engine.storageUsage(path);
      final freed = before.skip(1).fold<int>(0, (a, b) => a + b) -
          after.skip(1).fold<int>(0, (a, b) => a + b);
      if (mounted) setState(() => status = 'Alignment cache cleared for $cleared render(s). '
          'Workspace allocation reduced by ${resourceSize(freed < 0 ? 0 : freed)}.'
          '${failed == 0 ? '' : ' $failed incomplete or invalid cache(s) retained.'}');
      await refresh();
    }, label: 'Clearing completed render cache');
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
        Card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ListTile(
          title: Text(proj.split('/').last),
          subtitle: Text(proj, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: busy ? null : () => open(proj),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(onPressed: busy ? null : () => open(proj), child: const Text('Open')),
            TextButton(onPressed: busy ? null : () => cleanup(proj), child: const Text('Delete')),
          ]),
          ),
          Padding(padding: const EdgeInsets.only(left: 12, bottom: 4),
            child: TextButton.icon(onPressed: busy ? null : () => manageStorage(proj),
              icon: const Icon(Icons.storage_outlined), label: const Text('Storage & cache'))),
        ])),
  ]);
  Widget _buildImportWindow() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Import', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilledButton.icon(onPressed: busy ? null : importPhotos, icon: const Icon(Icons.add_photo_alternate), label: const Text('+ Import Photos')),
      if (Platform.isAndroid || Platform.isIOS) ...[
        FilledButton.tonalIcon(onPressed: busy ? null : () => captureFromCamera(), icon: const Icon(Icons.camera_alt_outlined), label: const Text('+ Camera')),
        TextButton.icon(onPressed: busy ? null : () => captureFromCamera(saved: true), icon: const Icon(Icons.photo_library_outlined), label: const Text('Saved captures')),
        TextButton.icon(onPressed: busy ? null : () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => const SavedVideos())),
          icon: const Icon(Icons.videocam_outlined), label: const Text('Videos')),
      ],
      DropdownButton<int>(value:stack,items:const [
        DropdownMenuItem(value:-1,child:Text('Default: HDR brackets')),
        DropdownMenuItem(value:0,child:Text('Default: Average stack')),
        DropdownMenuItem(value:1,child:Text('Default: Consensus stack')),
        DropdownMenuItem(value:2,child:Text('Default: Clean plate')),
      ],onChanged:busy?null:(v){if(v!=null) setState((){ for(final g in _angleGroups) {g.settings ??= angleSettings(g);} stack=v; persist(); });}),
      DropdownButton<int>(
        value: _formatFilter,
        items: const [
          DropdownMenuItem(value: 0, child: Text('Format: RAW / JPG / PNG')),
          DropdownMenuItem(value: 1, child: Text('Format: RAW (LibRaw compatible)')),
          DropdownMenuItem(value: 2, child: Text('Format: JPG / PNG')),
        ],
        onChanged: busy ? null : (v) { if (v != null) { setState(() { _formatFilter = v; }); } },
      ),
    ]),
    const SizedBox(height: 14),
    Wrap(alignment:WrapAlignment.spaceBetween,crossAxisAlignment:WrapCrossAlignment.center,children:[
      Text('Photos (${_importedPhotos.length})', style: Theme.of(context).textTheme.titleMedium),
      if (_importedPhotos.isNotEmpty) OutlinedButton.icon(onPressed:busy?null:_batchEdit,
        icon:const Icon(Icons.library_add_check_outlined),label:const Text('Batch presets')),
    ]),
    const SizedBox(height: 8),
    if (_importedPhotos.isEmpty)
      const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No photos imported yet. Tap + Import Photos or + Camera.')))
    else
      for (var idx = 0; idx < _importedPhotos.length; idx++)
        Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Photo ${idx + 1} · ${_importedPhotos[idx].fileName}', maxLines: 2,
              overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall),
            Text('${_importedPhotos[idx].angleLabel} · ${_importedPhotos[idx].exposureLabel}'
              '${_importedPhotos[idx].edited ? ' · Edited' : ''}'),
            Wrap(spacing: 4, children: [
              FilledButton.tonal(onPressed: busy ? null : () => _developPhoto(idx), child: const Text('Edit')),
              TextButton(onPressed: busy ? null : () => _viewPhoto(_importedPhotos[idx]), child: const Text('Original')),
              IconButton(tooltip: 'Remove photo', onPressed: busy ? null : () => _removePhoto(idx),
                icon: const Icon(Icons.remove_circle_outline)),
            ]),
          ]))),
    const SizedBox(height: 14),
    Wrap(spacing: 10, runSpacing: 10, children: [
      OutlinedButton.icon(onPressed: busy || _importedPhotos.isEmpty ? null : analyzeImported, icon: const Icon(Icons.analytics_outlined), label: const Text('Analyze')),
      FilledButton.icon(onPressed: busy || _importedPhotos.isEmpty ? null : openOrganizeModal, icon: const Icon(Icons.grid_view), label: const Text('Organize')),
    ]),
  ]);
  Widget _buildMergeWindow(TextStyle monoStyle) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Merge', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    const Text('Choose HDR or a composite algorithm for each angle.'),
    _checkpointControls(),
    if (_angleGroups.isNotEmpty) ...[
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: busy || stepProcessing || !_angleGroups.any((g) => !g.merged) ? null : mergeAllAngles,
        icon: const Icon(Icons.layers_outlined),
        label: const Text('Merge all')),
      if (stepProcessing)
        Text('Turn off step processing to merge all angles.', style: Theme.of(context).textTheme.bodySmall),
      if (_batchTotal > 0) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(value: progress.clamp(0.0, 1.0).toDouble()),
        Text('${_batchIndex + 1} of $_batchTotal angles · ${_batchAngle ?? ""}'),
      ],
      const SizedBox(height: 12),
    ],
    if ((processing && root != null) || _batchTotal > 0)
      OutlinedButton(onPressed:_activity?.cancellationRequested == true ? null : requestCancel,child:Text(_activity?.cancellationRequested == true ? 'Cancel requested' : 'Cancel')),
    if(root!=null && completed<5 && _angleGroups.isEmpty)
      FilledButton(onPressed:busy?null:resume,child:const Text('Resume project'))
    else if (_angleGroups.isEmpty)
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('No organized angles yet.'),
        const SizedBox(height: 8),
        FilledButton(onPressed: busy || _importedPhotos.isEmpty ? null : openOrganizeModal, child: const Text('Organize photos')),
      ])))
    else
      for (var gIdx = 0; gIdx < _angleGroups.length; gIdx++)
        Card(margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(_angleGroups[gIdx].angleLabel, style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            Text(_angleGroups[gIdx].note.startsWith('Failed:') ? 'Failed' : _angleGroups[gIdx].merged ? 'Merged' : 'Pending', style: monoStyle.copyWith(fontSize: 12, color: _angleGroups[gIdx].note.startsWith('Failed:') ? StudioColors.accentDanger : _angleGroups[gIdx].merged ? StudioColors.accentSuccess : StudioColors.textMuted)),
          ]),
          const SizedBox(height: 6),
          Text('${_angleGroups[gIdx].photoPaths.length} photo(s) · ${_angleGroups[gIdx].note}'),
          Text('${angleSettings(_angleGroups[gIdx]).algorithm.isHdr ? "HDR" : "Composite"} · ${angleSettings(_angleGroups[gIdx]).algorithm.label}',
            style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 10),
          AnglePhotoGrid(photos: _anglePhotos(_angleGroups[gIdx]),
            cache: _angleThumbnails, onPhoto: busy ? null : _viewPhoto),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(onPressed: busy ? null : () => mergeAngleGroup(gIdx), child: const Text('Merge')),
            OutlinedButton.icon(onPressed: busy ? null : () => tuneMerge(angleIndex: gIdx),
              icon: const Icon(Icons.tune), label: const Text('Settings')),
            OutlinedButton.icon(onPressed: busy ? null : () => developAngle(gIdx), icon: const Icon(Icons.exposure), label: const Text('Develop')),
            if (_angleGroups[gIdx].merged)
              OutlinedButton.icon(onPressed: busy ? null : () => openAngleViewer(gIdx, compare: true), icon: const Icon(Icons.compare), label: const Text('Compare')),
            if(_angleGroups[gIdx].merged)
              OutlinedButton(onPressed:busy?null:()=>setState((){
                root=_angleGroups[gIdx].projectPath;completed=5;tab=4;
              }),child:const Text('Export angle')),
          ]),
          if (_angleGroups[gIdx].merged && _angleGroups[gIdx].mergedOutputPath != null) ...[
            const SizedBox(height: 12),
            quality(_angleGroups[gIdx].projectPath!),
            Container(height: 180, width: double.infinity, decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)), clipBehavior: Clip.antiAlias, child: !supportedRawName(_angleGroups[gIdx].mergedOutputPath!) && File(_angleGroups[gIdx].mergedOutputPath!).existsSync() ? InkWell(onTap: () => openAngleViewer(gIdx), child: Image.file(displayThumbnail(File(_angleGroups[gIdx].mergedOutputPath!)), key: ValueKey('merge-$gIdx-$previewRevision'), fit: BoxFit.cover, cacheWidth: 1000)) : Center(child: Text('Merged preview ready: ${_angleGroups[gIdx].angleLabel}'))),
          ],
        ]))),
  ]);

  Widget _buildStitchWindow(File? preview) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('Stitch', style: Theme.of(context).textTheme.titleLarge),
    _checkpointControls(),
    if (_stitchSource == StitchSourceMode.singlePhotos)
      const Text('Use 2–16 overlapping photos, one per view. Use matching exposures for RAW. Exports 16-bit sRGB PNG. Values outside SDR range are clipped and counted.')
    else const Text('Rebuild angles from source photos using their individual settings. Use either all HDR or all composite algorithms. Reviewed angles must be merged first.'),
    const SizedBox(height: 12),
    OutlinedButton.icon(onPressed: busy ? null : tunePanorama,
        icon: const Icon(Icons.tune), label: const Text('Develop panorama')),
    const SizedBox(height: 8),
    DropdownButtonFormField<StitchSourceMode>(
      initialValue: _stitchSource,
      decoration: const InputDecoration(labelText: 'Stitch source'),
      items: const [
        DropdownMenuItem(value: StitchSourceMode.mergedAngles, child: Text('Reviewed brackets')),
        DropdownMenuItem(value: StitchSourceMode.singlePhotos, child: Text('Single photos · JPEG / RAW')),
        DropdownMenuItem(value: StitchSourceMode.directPhotos, child: Text('Organized originals')),
      ],
      onChanged: busy ? null : (v) { if (v != null) { setState(() => _stitchSource = v); persist(); } },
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
      onChanged: busy ? null : (v) { projection = v!; _geometryChanged(); },
    ),
    if (projection >= 0) ...[
      SwitchListTile(title: const Text('Use calibrated lens profile'), value: calibrated, onChanged: busy ? null : (v) {
        HapticsHelper.light();
        calibrated = v; _geometryChanged();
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
    SwitchListTile(title: const Text('Match overlap exposure and color'),
      subtitle: const Text('Optional bounded correction from consistent overlaps. Alters relative radiance.'),
      value: balanceOverlap, onChanged: busy ? null : (v) { balanceOverlap=v; _geometryChanged(); }),
    if(projection>=0)
      SwitchListTile(title: const Text('Level horizon'),
        subtitle: const Text('Estimate level from consistent camera up directions.'),
        value: levelHorizon, onChanged: busy ? null : (v) { levelHorizon=v; _geometryChanged(); }),
    const SizedBox(height: 14),
    Wrap(spacing: 10, runSpacing: 10, children: [
      FilledButton.icon(onPressed: busy ? null : () => runStitch(sourceMode: _stitchSource), icon: const Icon(Icons.panorama_horizontal), label: const Text('Run Stitch')),
      if (processing && root != null) OutlinedButton(onPressed: _activity?.cancellationRequested == true ? null : requestCancel, child: Text(_activity?.cancellationRequested == true ? 'Cancel requested' : 'Cancel')),
    ]),
    const SizedBox(height: 16),
    Text('Stitch output preview', style: Theme.of(context).textTheme.titleMedium),
    const SizedBox(height: 8),
    if (preview != null && preview.existsSync()) ...[
      quality(preview.parent.parent.path),
      OutlinedButton(onPressed: busy ? null : () => setState(() {
        root=preview.parent.parent.path; completed=5; tab=4;
      }), child: const Text('Export panorama')),
    ],
    if (preview != null && preview.existsSync())
      InkWell(onTap: openPanoramaViewer, child: Image.file(displayThumbnail(preview), key: ValueKey('stitch-$root-$previewRevision'), cacheWidth: 1600))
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
      if (completed >= 4)
        OutlinedButton.icon(onPressed: busy ? null : developActive,
          icon: const Icon(Icons.tune), label: const Text('Edit output')),
      if (completed >= 3) ...[
        SwitchListTile(title: const Text('Crop high-bit-depth exports'),
          subtitle: const Text('Largest fully covered rectangle. Original render is preserved.'),
          value: cropExport, onChanged: busy ? null : (v) => setState(() => cropExport = v)),
        const ListTile(title: Text('Working space'), subtitle: Text('Linear Rec.709 / sRGB primaries · float32')),
        ListTile(title: const Text('Output primaries'), trailing: DropdownButton<OutputSpace>(
          value: outputSpace, items: [for(final space in OutputSpace.values)
            DropdownMenuItem(value: space,child:Text(space.label))],
          onChanged: busy ? null : (space) { if(space!=null) {
            setState(() {
            outputSpace=space; outputTransfer=space.transfers.first;
          });
          } })),
        Card(child: ListTile(title: const Text('OpenEXR · 32-bit float'),
          subtitle: const Text('Selected linear primaries, coverage alpha. No tone mapping or LUT.'),
          trailing: FilledButton(onPressed: busy ? null : () => exportQuality(0), child: const Text('Export')))),
        Card(child: ListTile(title: const Text('Ultra HDR JPEG'),
          subtitle: const Text('SDR base with 4× gain map (4-stop headroom) from the linear master. No LUT/ICC.'),
          trailing: FilledButton(onPressed: busy ? null : () => exportQuality(3), child: const Text('Export')))),
        Card(child: ListTile(title: const Text('OpenEXR · 16-bit half'),
          subtitle: const Text('Half-precision linear master with whiteLuminance attribute; rejects out-of-range values.'),
          trailing: FilledButton(onPressed: busy ? null : () => exportQuality(2), child: const Text('Export')))),
        ListTile(title: const Text('TIFF ICC output profile'),
          subtitle: Text(outputIcc == null ? 'Built-in RGB matrix/TRC profile' : File(outputIcc!).uri.pathSegments.last),
          onTap: busy?null:() async {
            final picked=await FilePicker.platform.pickFiles(type:FileType.any);
            final path=picked?.files.single.path;
            if(path!=null&&mounted) {
              if(!RegExp(r'\.(icc|icm)$',caseSensitive:false).hasMatch(path)) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Choose an RGB matrix/TRC ICC or ICM profile.')));
              } else { setState(()=>outputIcc=path); }
            }
          }, trailing: IconButton(tooltip:'Remove custom ICC profile',icon:const Icon(Icons.clear),
            onPressed:busy||outputIcc==null?null:()=>setState(()=>outputIcc=null))),
        if(outputIcc!=null) const ListTile(subtitle:Text('TIFF uses the imported ICC primaries and curves; EXR uses the selected output primaries.')),
        if(outputIcc==null)
        ListTile(title: const Text('TIFF transfer'), trailing: DropdownButton<OutputTransfer>(
          value: outputTransfer, items: [for(final transfer in outputSpace.transfers)
            DropdownMenuItem(value:transfer,child:Text(transfer.label))],
          onChanged: busy ? null : (v) { if(v!=null) setState(()=>outputTransfer=v); })),
        ListTile(title: const Text('Developed TIFF'),
          subtitle: const Text('Uses the saved Develop settings. EXR ignores display development.'),
          trailing: OutlinedButton(onPressed: busy || completed < 4 ? null : developActive, child: const Text('Develop'))),
        ListTile(title: const Text('TIFF display LUT (.cube)'),
          subtitle: Text(outputLut == null ? 'None' : File(outputLut!).uri.pathSegments.last),
          onTap: busy?null:() async {
            final picked=await FilePicker.platform.pickFiles(type:FileType.any);
            final path=picked?.files.single.path;
            if(path!=null&&mounted) {
              if(!path.toLowerCase().endsWith('.cube')) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Choose a .cube 3D LUT.')));
              } else { setState(()=>outputLut=path); }
            }
          }, trailing: IconButton(tooltip:'Remove export LUT',icon:const Icon(Icons.clear),
            onPressed:busy||outputLut==null?null:()=>setState(()=>outputLut=null))),
        Card(child: ListTile(title: const Text('TIFF · 16-bit'),
          subtitle: const Text('Selected primaries/transfer, embedded ICC, coverage alpha. HDR tone mapped; SDR clamped.'),
          trailing: FilledButton(onPressed: busy ? null : () => exportQuality(1), child: const Text('Export')))),
      ],
      if (completed >= 5 && File('$root/preview/preview.png').existsSync())
        Card(child: ListTile(title: const Text('Developed PNG (preview.png)'), subtitle: Text('$root/preview/preview.png'), trailing: FilledButton(onPressed: busy ? null : () => exportFile('preview/preview.png'), child: const Text('Export')))),
      for (final name in ['master/panorama.hdr', 'master/panorama.png', 'master/stack.png'])
        if (File('$root/$name').existsSync())
          Card(child: ListTile(title: Text('Original render master (${name.split('/').last})'), subtitle: Text('$root/$name'), trailing: FilledButton(onPressed: busy ? null : () => exportFile(name), child: const Text('Export')))),
      if (!File('$root/preview/preview.png').existsSync() && !File('$root/master/panorama.hdr').existsSync() && !File('$root/master/stack.png').existsSync() && !File('$root/master/panorama.png').existsSync())
        const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('Run Merge or Stitch first to generate exportable outputs.'))),
    ],
  ]);

  @override
  Widget build(BuildContext context) {
    final preview = stitchedOutputPath == null ? null : File('${File(stitchedOutputPath!).parent.parent.path}/preview/preview.png');
    final bp = studioBreakpointForWidth(MediaQuery.sizeOf(context).width);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bottomPad = bottomInset > 20 ? bottomInset : 20.0;
    const monoStyle = TextStyle(fontFamily: 'JetBrains Mono', fontFamilyFallback: ['Fira Code', 'SF Mono', 'monospace'], fontFeatures: [FontFeature.tabularFigures()], color: StudioColors.textSecondary);
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Container(width: 8, height: 8, decoration: const BoxDecoration(color: StudioColors.accentPrimary, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('HDRer · ${_windowTitles[tab]}', maxLines: 1, overflow: TextOverflow.ellipsis),
              const VersionIndicator(),
            ],
          )),
        ]),
        actions: [
          IconButton(tooltip: 'Develop', icon: const Icon(Icons.tune), onPressed: busy ? null : chooseDevelop),
          IconButton(tooltip: 'Diagnostics', icon: const Icon(Icons.bug_report_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const DiagnosticsScreen()))),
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
        padding: EdgeInsets.fromLTRB(12, 10, 12, bottomPad),
        children: [
          Card(child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: busy ? StudioColors.accentPrimary : taskFailed ? StudioColors.accentDanger : StudioColors.accentSuccess, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Text(busy ? 'BENCH ACTIVE' : taskFailed ? 'ERROR' : 'NOMINAL', style: monoStyle.copyWith(fontSize: 11, color: StudioColors.textAccent)),
              const Spacer(),
              Text(root == null ? 'NO PROJECT' : root!.split('/').last, style: monoStyle.copyWith(fontSize: 11, color: StudioColors.textMuted)),
            ]),
            const SizedBox(height: 6),
            Text(status, style: Theme.of(context).textTheme.bodyMedium),
          ]))),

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
