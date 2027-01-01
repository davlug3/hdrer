import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'camera_capabilities.dart';
import 'capture_plan.dart';
import 'diagnostic_log.dart';
import 'saved_captures.dart';
import 'studio_theme.dart';
import 'widgets/global_status.dart';
import 'widgets/preview_monitor.dart';
import 'widgets/resettable_slider.dart';

Future<Directory> captureRoot() async =>
    Directory('${(await getApplicationDocumentsDirectory()).path}/captures')
        .create(recursive: true);

class CameraSettings {
  int iso = 100, ns = 8000000, count = 3, stops = 1, delay = 0;
  double? focus;
  String? cameraId;
  String? physicalCameraId;
  String format = 'dng';
  int quality = 100;
  int awbMode = 1;
  bool awbLock = false, torch = false, autoExposure = false;
  // 'manual' | 'av' | 'tv' | 'auto'. autoExposure mirrors mode != manual
  // for legacy paths; priority modes are single-shot only (see settings).
  String exposureMode = 'manual';
  String metering = 'matrix';
  String afMode = 'afc';
  int evIndex = 0;
  double? aperture, kelvin;
  double tint = 0;
  double zoom = 1;
  bool ois = false;
  bool professional = true, grid = false;
}

enum _CameraToolTab {
  exposure,
  focus,
  color,
  bracket,
  scopes,
}

enum _GridOverlayMode {
  thirds,
  golden,
  crosshair,
}

/// Focus reticle overlay. Positioned must be a direct child of Stack;
/// wrapping it in IgnorePointer (the previous structure) throws
/// 'ParentData is not a subtype of StackParentData' on every rebuild
/// after the first tap and ANRs the app. Keep this order.
Widget buildFocusReticle(Offset pos) => Positioned(
      left: pos.dx - 28,
      top: pos.dy - 28,
      child: IgnorePointer(
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            border: Border.all(color: StudioColors.accentPrimary, width: 1.5),
            borderRadius: BorderRadius.circular(6),
          ),
        ),
      ),
    );

/// Largest size with [aspect] (w/h) that fits [available]. The preview
/// container is sized with this so the platform feed fills it exactly:
/// no letterbox mismatch between the TextureView transform, the grid,
/// and tap coordinates (all three share this rect).
Size fitPreviewSize(Size available, double aspect) {
  if (aspect <= 0 || !aspect.isFinite ||
      available.width <= 0 || available.height <= 0 ||
      !available.width.isFinite || !available.height.isFinite) {
    return available;
  }
  var w = available.width;
  var h = w / aspect;
  if (h > available.height) {
    h = available.height;
    w = h * aspect;
  }
  return Size(w, h);
}

/// Clamps a reticle center so the 56dp square stays fully inside a
/// preview of [size] (28dp half-size margin, shrunk on tiny previews).
Offset clampToPreview(Offset pos, Size size) {
  final mx = math.min(28.0, size.width / 2);
  final my = math.min(28.0, size.height / 2);
  return Offset(
    pos.dx.clamp(mx, size.width - mx),
    pos.dy.clamp(my, size.height - my),
  );
}

/// Exposure-mode segmented switch overlay (M/Av/Tv/Auto). Must be a
/// direct Stack child builder like buildFocusReticle.
Widget buildExposureSwitch({
  required String selected,
  required bool busy,
  required bool single,
  required bool avEnabled,
  required bool tvAutoEnabled,
  required ValueChanged<String> onChanged,
}) =>
    Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.all(3),
      child: SegmentedButton<String>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          textStyle: const TextStyle(fontSize: 12),
        ),
        segments: [
          const ButtonSegment(value: 'manual', label: Text('Manual')),
          ButtonSegment(
              value: 'av', label: const Text('Av'), enabled: single && avEnabled),
          ButtonSegment(
              value: 'tv', label: const Text('Tv'), enabled: single && tvAutoEnabled),
          ButtonSegment(
              value: 'auto',
              label: const Text('Auto'),
              enabled: single && tvAutoEnabled),
        ],
        selected: {selected},
        onSelectionChanged: busy ? null : (sel) => onChanged(sel.first),
      ),
    );

/// Metered-actuals chip overlay (AE snapshot result).
Widget buildActualExposureChip(String text) => Positioned(
      left: 12,
      bottom: 148,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text('Metered $text',
                style: const TextStyle(fontSize: 12, color: Colors.white)),
          ),
        ),
      ),
    );

/// Reference-style exposure-mode pill (e.g. "MANUAL · DNG"). Tapping it
/// opens the full Manual/Av/Tv/Auto segmented switch (see _buildDock).
Widget buildModePill({
  required String label,
  required bool open,
  required VoidCallback? onTap,
}) =>
    Material(
      color: const Color(0xCC111111),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: StudioColors.accentPrimaryHover,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                open ? Icons.expand_less : Icons.expand_more,
                size: 17,
                color: StudioColors.accentPrimaryHover,
              ),
            ],
          ),
        ),
      ),
    );

/// Large circular capture button (reference-style white shutter disc).
/// The frame count rides as a badge so no text competes with the disc.
Widget buildCaptureShutter({
  required bool busy,
  required bool enabled,
  required int count,
  required VoidCallback? onPressed,
}) =>
    Tooltip(
      message: busy ? 'Capturing' : 'Capture $count',
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: enabled && !busy ? Colors.white : Colors.white38,
            shape: const CircleBorder(
              side: BorderSide(color: Colors.black, width: 3),
            ),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: enabled && !busy ? onPressed : null,
              child: SizedBox(
                width: 72,
                height: 72,
                child: busy
                    ? const Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            color: Colors.black,
                          ),
                        ),
                      )
                    : const Icon(
                        Icons.camera_alt,
                        size: 26,
                        color: Colors.black,
                      ),
              ),
            ),
          ),
          if (count > 0)
            Positioned(
              right: -4,
              top: -4,
              child: IgnorePointer(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: const BoxDecoration(
                    color: StudioColors.accentPrimary,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '$count',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

/// Rear logical cameras as zoom-pill segments, labeled by focal ratio to
/// the median rear focal length ("1x" = main). Fewer than two distinct
/// rear focals (common single-lens devices) yields no pill; physical-lens
/// routing in JPEG remains available from the Exposure panel dropdown.
List<({String id, String label})> rearZoomOptions(List<Map> cameras) {
  final rear = <({String id, double focal})>[];
  for (final camera in cameras) {
    if (camera['facing']?.toString().toLowerCase() != 'rear') continue;
    final id = camera['id']?.toString();
    final focals = camera['focalLengthsMm'];
    if (id == null || id.isEmpty || focals is! List) continue;
    final focal = focals.whereType<num>().firstOrNull?.toDouble();
    if (focal == null || focal <= 0) continue;
    rear.add((id: id, focal: focal));
  }
  rear.sort((a, b) => a.focal.compareTo(b.focal));
  final deduped = <({String id, double focal})>[];
  for (final entry in rear) {
    if (deduped.isNotEmpty &&
        (entry.focal - deduped.last.focal).abs() < 0.05) {
      continue;
    }
    deduped.add(entry);
  }
  if (deduped.length < 2) return const [];
  final main = deduped[deduped.length ~/ 2].focal;
  String labelFor(double focal) {
    final ratio = focal / main;
    if ((ratio - 1).abs() < 0.06) return '1x';
    var text = ratio.toStringAsFixed(1);
    if (text.endsWith('.0')) text = text.substring(0, text.length - 2);
    return '${text}x';
  }

  return [
    for (final entry in deduped) (id: entry.id, label: labelFor(entry.focal)),
  ];
}

class ProCamera extends StatefulWidget {

  const ProCamera({
    super.key,
    required this.settings,
    required this.stack,
    required this.remaining,
    this.requiredFormat,
  });

  final CameraSettings settings;
  final bool stack;
  final int remaining;
  final String? requiredFormat;

  @override
  State<ProCamera> createState() => _ProCameraState();
}

class _ProCameraState extends State<ProCamera> with WidgetsBindingObserver {
  static const view = 'hdrer/pro-camera';

  MethodChannel? channel;
  SharedPreferences? prefs;
  int generation = 0;
  List<Map> camerasAvailable = [];
  String? nextCamera;
  String? nextPhysicalCamera;
  String get cameraKey => 'camera.last.${s.format}';
  String get sequenceKey => '$preferenceKey.${widget.stack ? "stack" : "hdr"}';

  void saveSettings() {
    if (sensor == null || prefs == null) return;
    unawaited(prefs!.setString(preferenceKey, jsonEncode({
      ...settings, 'grid': s.grid, 'gridMode': gridMode.index, 'level': showLevel,
    })));
    unawaited(prefs!.setString(sequenceKey, jsonEncode({
      'mode': mode, 'count': s.count, 'stops': s.stops, 'delay': s.delay,
      'custom': custom, 'isoCustom': isoCustom, 'focusCustom': focusCustom,
    })));
  }

  Future<void> switchCamera(String id) async {
    if (busy || closed || (id == s.cameraId && s.physicalCameraId == null)) return;
    s.physicalCameraId = null;
    nextPhysicalCamera = null;
    saveSettings();
    debounce?.cancel();
    setState(() => busy = true);
    channel?.setMethodCallHandler(null);
    try {
      await channel?.invokeMethod<void>('close');
      if (!mounted || closed) return;
      setState(() {
        nextCamera = id;
        generation++;
        channel = null;
        sensor = null;
        cameraCapabilities = null;
        busy = false;
        focusReticle = null;
        status = 'Opening camera…';
      });
    } catch (e) { fail(e); }
  }
  Future<void> switchPhysicalCamera(String? id) async {
    if (busy || closed || id == s.physicalCameraId) return;
    saveSettings();
    debounce?.cancel();
    setState(() {
      busy = true;
      s.physicalCameraId = id;
      nextCamera = s.cameraId;
      nextPhysicalCamera = id;
    });
    channel?.setMethodCallHandler(null);
    try {
      await channel?.invokeMethod<void>('close');
      if (!mounted || closed) return;
      setState(() {
        generation++;
        channel = null;
        sensor = null;
        cameraCapabilities = null;
        busy = false;
        focusReticle = null;
        status = 'Opening physical lens…';
      });
    } catch (e) { fail(e); }
  }
  SensorLimits? sensor;
  Map<Object?, Object?> capabilities = {};
  CameraCapabilities? cameraCapabilities;

  String mode = 'default';
  String custom = '-2, 0, 1.5';
  String isoCustom = '100, 200, 400';
  String focusCustom = '0.1, 0.5, 0.9';

  double get maxZoom => cameraCapabilities?.maxZoom ??
      (capabilities['maxZoom'] as num?)?.toDouble() ?? 1;
  List<int> get awbModes => (capabilities['awbModes'] as List? ?? const [])
      .whereType<num>()
      .map((v) => v.toInt())
      .toList();
  List<double> get apertures => (capabilities['apertures'] as List? ?? const [])
      .whereType<num>()
      .map((v) => v.toDouble())
      .toList();
  int get evMin => (capabilities['evMin'] as num?)?.toInt() ?? 0;
  int get evMax => (capabilities['evMax'] as num?)?.toInt() ?? 0;
  double get evStep => (capabilities['evStep'] as num?)?.toDouble() ?? 0;
  bool supports(String key) =>
      cameraCapabilities?.supports(key) ?? capabilities[key] == true;

  CameraSettings get s => widget.settings;
  bool busy = false, closed = false;
  bool controlsExpanded = false;
  bool modeSwitchOpen = false;
  bool _histogramInset = true;
  String? lastCapturePath;
  bool showLevel = true;
  _CameraToolTab activeTab = _CameraToolTab.exposure;
  _GridOverlayMode gridMode = _GridOverlayMode.thirds;
  Offset? focusReticle;
  String? error;
  String status = 'Opening rear camera…';
  Timer? debounce;
  double? tapX, tapY;
  String? actualExposure;
  void _setAfMode(String m) {
    s.afMode = m;
    if (m == 'mf' && s.focus == null && sensor?.focus == true) s.focus = 0.5;
    if (m != 'mf') s.focus = null;
  }

  void _setExposureMode(String m) {
    s.exposureMode = m;
    s.autoExposure = m != 'manual';
  }

  Future<void> _autoExposeSnapshot() async {
    if (busy || closed || channel == null) return;
    setState(() => status = 'Metering auto-exposure…');
    try {
      final r = await channel!.invokeMapMethod<Object?, Object?>('aeSnapshot');
      final ns = (r?['exposureNs'] as num?)?.toInt();
      final iso = (r?['iso'] as num?)?.toInt();
      final limits = sensor;
      if (ns == null || iso == null || limits == null) {
        throw StateError('No metered exposure reported');
      }
      final snappedIso = closestStop(exposureStops(limits.minIso, limits.maxIso, iso: true), iso);
      final snappedNs = closestStop(exposureStops(limits.minNs, limits.maxNs, iso: false), ns);
      setState(() => actualExposure = '${shutterLabel(snappedNs)} · ISO $snappedIso');
      DiagnosticLog.event('camera', 'AE snapshot: ${shutterLabel(ns)} · ISO $iso');
      if (s.exposureMode == 'manual') {
        update(() { s.iso = snappedIso; s.ns = snappedNs; });
      }
    } catch (e) {
      if (mounted) setState(() => status = 'Auto-exposure metering unavailable: $e');
    }
  }
  bool panoramaGuidance = false;
  int panoramaStepDeg = 30;
  double gyroYawDeg = 0, gyroPitchDeg = 0, gyroRollDeg = 0;
  Timer? gyroTimer;
  final FocusNode _focusNode = FocusNode();
  bool _focusOptionsOpen = false;

  @override
  void initState() {
    super.initState();
    cameraFullscreen.value = true;
    unawaited(_refreshLastCapture());
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(() {
      if (!mounted || closed) return;
      if (_focusNode.hasFocus != _focusOptionsOpen) {
        setState(() => _focusOptionsOpen = _focusNode.hasFocus);
      }
    });
  }

  void closeCamera() {
    if (closed) return;
    saveSettings();
    closed = true;
    DiagnosticLog.event('camera', 'Closed');
    debounce?.cancel();
    gyroTimer?.cancel();
    gyroTimer = null;
    channel?.setMethodCallHandler(null);
    unawaited(channel?.invokeMethod<void>('close').catchError((Object _) {}));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      closeCamera();
      if (mounted) {
        setState(() => error = 'Camera paused. Go back and reopen it.');
      }
    }
  }

  @override
  void dispose() {
    cameraFullscreen.value = false;
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    closeCamera();
    super.dispose();
  }

  void fail(Object e) {
    DiagnosticLog.event('camera', 'Failed: $e');
    if (!mounted || closed) return;
    closeCamera();
    setState(() {
      busy = false;
      error = e is PlatformException ? e.message ?? e.code : e.toString();
    });
  }

  /// Reopen the same camera after a failure closed it (error screen Retry).
  Future<void> _retryCamera() async {
    if (!mounted) return;
    final old = channel;
    channel = null;
    old?.setMethodCallHandler(null);
    setState(() {
      closed = false;
      busy = true;
    });
    try {
      await old?.invokeMethod<void>('close');
    } catch (_) {
      // Already closed by fail(); reopening proceeds in setState below.
    }
    if (!mounted) return;
    setState(() {
      error = null;
      nextCamera = s.cameraId;
      generation++;
      sensor = null;
      cameraCapabilities = null;
      busy = false;
      focusReticle = null;
      status = 'Opening camera\u2026';
    });
  }

  Future<void> connect(int id) async {
    if (closed) return;
    DiagnosticLog.event('camera', 'Opening camera');
    final bridge = MethodChannel('$view/$id');
    channel = bridge;
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'failed') fail(call.arguments.toString());
    });
    try {
      final format = nextCamera != null ? s.format : widget.requiredFormat ??
          await showDialog<String>(
            context: context,
            builder: (context) => SimpleDialog(
              title: const Text('Capture format'),
              children: [
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, 'dng'),
                  child: const Text('Bayer RAW (DNG)'),
                ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, 'jpg'),
                  child: const Text('JPEG'),
                ),
              ],
            ),
          );
      if (!mounted || closed) return;
      if (format == null) {
        Navigator.pop(context);
        return;
      }
      s.format = format;
      if (format != 'jpg') s.physicalCameraId = null;
      final cameras = await GlobalActivity.track(
            'Discovering cameras',
            () => bridge.invokeListMethod<Object?>('cameras', {'format': format}),
          ) ??
          [];
      if (!mounted || closed) return;
      final options = cameras.whereType<Map>().toList();
      if (options.isEmpty) {
        throw StateError('No rear camera reports the requested manual capture capability.');
      }
      camerasAvailable = options;
      prefs = await SharedPreferences.getInstance();
      if (!mounted || closed) return;
      final preferred = nextCamera ?? prefs!.getString(cameraKey);
      nextCamera = null;
      String? selected;
      if (preferred != null && options.any((o) => o['id'] == preferred)) {
        selected = preferred;
      } else if (options.length == 1) {
        selected = options.first['id'] as String;
      } else {
        selected = await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('Select camera'),
            children: [
              for (final camera in options)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, camera['id']),
                  child: Text(camera['label'].toString()),
                ),
            ],
          ),
        );
      }
      if (!mounted || closed) return;
      if (selected == null) {
        Navigator.pop(context);
        return;
      }
      s.cameraId = selected;
      final selectedPhysical = nextPhysicalCamera ?? s.physicalCameraId;
      nextPhysicalCamera = null;
      final data = await GlobalActivity.track(
        'Opening camera',
        () => bridge.invokeMapMethod<Object?, Object?>('start', {
          'cameraId': selected,
          if (selectedPhysical != null) 'physicalCameraId': selectedPhysical,
        }),
      );
      if (closed || !mounted) return;
      if (data == null) throw StateError('Camera did not report capabilities.');
      final selectedLens = options.cast<Map>().firstWhere(
        (option) => option['id'] == selected,
        orElse: () => <Object?, Object?>{},
      );
      final negotiated = CameraCapabilities.fromMap(
        data,
        lens: selectedLens.isEmpty ? null : selectedLens.cast<Object?, Object?>(),
      );
      final limits = SensorLimits.fromMap(data);
      cameraCapabilities = negotiated;
      capabilities = data;
      unawaited(prefs!.setString(cameraKey, selected));
      mode = 'default';
      s.zoom = 1;
      s.iso = 100; s.ns = 8000000; s.focus = null; s.aperture = null;
      s.ois = false; s.awbMode = 1; s.awbLock = false; s.autoExposure = false; s.exposureMode = 'manual'; s.metering = 'matrix'; s.afMode = 'afc';
      s.evIndex = 0; s.count = 3; s.delay = 0; s.stops = 1;
      s.tint = 0; s.kelvin = null; s.grid = false; s.quality = 100;
      gridMode = _GridOverlayMode.thirds; showLevel = true;
      custom = '-2, 0, 1.5'; isoCustom = '100, 200, 400'; focusCustom = '0.1, 0.5, 0.9';
      await restoreSettings();
      if (!mounted || closed) return;
      s.torch = false; // Never energize a torch from persisted settings.
      s.zoom = s.zoom.clamp(1.0, maxZoom).toDouble();
      if (!supports('ois')) s.ois = false;
      DiagnosticLog.event(
        'camera',
        'Sensor ISO ${limits.minIso}-${limits.maxIso}; exposure ${limits.minNs}-${limits.maxNs} ns; focus=${limits.focus}; max frames=${limits.maxFrames}',
      );
      final capacity = math.min(widget.remaining, limits.maxFrames);
      if (capacity < 1) throw StateError('No remaining capture capacity.');
      if (capacity < 2 || (mode == 'default' && !widget.stack && capacity < 3)) mode = 'single';
      if (awbModes.isNotEmpty && !awbModes.contains(s.awbMode)) {
        s.awbMode = awbModes.contains(1) ? 1 : awbModes.first;
      }
      if (!supports('awbLock')) s.awbLock = false;
      if (!supports('torch')) s.torch = false;
      if (!supports('kelvin')) s.kelvin = null;
      if (!supports('apertureControl') || !apertures.contains(s.aperture)) s.aperture = null;
      if (mode == 'focus' && !supports('focusBracket')) mode = 'single';
      if (!const ['manual', 'av', 'tv', 'auto'].contains(s.exposureMode)) s.exposureMode = 'manual';
      if (mode != 'single') s.exposureMode = 'manual';
      if (s.exposureMode == 'av' && !supports('apertureControl')) s.exposureMode = 'manual';
      if ((s.exposureMode == 'tv' || s.exposureMode == 'auto') && !supports('autoExposure')) s.exposureMode = 'manual';
      s.autoExposure = s.exposureMode != 'manual';
      if (!const ['matrix', 'center', 'spot'].contains(s.metering)) s.metering = 'matrix';
      if (!const ['afc', 'afs', 'mf'].contains(s.afMode)) s.afMode = 'afc';
      if (s.afMode == 'mf' && !supports('focus')) s.afMode = 'afc';
      s.evIndex = s.evIndex.clamp(evMin, evMax).toInt();
      s.iso = closestStop(exposureStops(limits.minIso, limits.maxIso, iso:true), s.iso);
      s.ns = closestStop(exposureStops(limits.minNs, limits.maxNs, iso:false), s.ns);
      final minimum = widget.stack || mode == 'burst' ? 2 : 3;
      if (s.count > capacity || s.count < minimum || (minimum == 3 && s.count.isEven)) {
        s.count = minimum;
      }
      if (!limits.focus) s.focus = null;
      setState(() {
        sensor = limits;
        status = '${s.format.toUpperCase()}  ·  ${data['camera']}';
      });
      await adjust();
    } catch (e) {
      fail(e);
    }
  }

  bool get rawBracket => Platform.isAndroid && s.format == 'dng' &&
      (mode == 'custom' || (mode == 'default' && !widget.stack));

  List<double> get bracketOffsets => mode == 'custom'
      ? custom.split(',').map((v) => double.parse(v.trim())).toList()
      : List.generate(s.count, (i) => ((i - s.count ~/ 2) * s.stops).toDouble());

  Map<String, Object?> get settings => {
        'iso': s.iso,
        'ns': s.ns,
        'focus': s.focus,
        'autoExposure': mode == 'single' && s.autoExposure,
        'exposureMode': mode == 'single' ? s.exposureMode : 'manual',
        'metering': s.metering,
        'afMode': s.afMode,
        'evIndex': mode == 'single' && s.autoExposure ? s.evIndex : 0,
        'awbMode': s.awbMode,
        'awbLock': s.awbLock,
        'aperture': s.aperture,
        'torch': s.torch,
        'zoom': s.zoom,
        'ois': supports('ois') && s.ois,
        'kelvin': s.kelvin,
        'tapX': tapX,
        'tapY': tapY,
        'tint': s.tint,
        'quality': s.quality,
      };

  String get preferenceKey => 'camera.v1.${s.format}.${s.cameraId}';

  Future<void> restoreSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(preferenceKey);
    if (value == null) return;
    try {
      final data = jsonDecode(value) as Map<String, dynamic>;
      s.iso = (data['iso'] as num?)?.toInt() ?? s.iso;
      s.ns = (data['ns'] as num?)?.toInt() ?? s.ns;
      s.focus = (data['focus'] as num?)?.toDouble();
      s.awbMode = (data['awbMode'] as num?)?.toInt() ?? 1;
      s.aperture = (data['aperture'] as num?)?.toDouble();
      s.kelvin = (data['kelvin'] as num?)?.toDouble();
      s.tint = ((data['tint'] as num?)?.toDouble() ?? 0).clamp(-100.0, 100.0).toDouble();
      s.quality = ((data['quality'] as num?)?.toInt() ?? 100).clamp(1, 100).toInt();
      s.grid = data['grid'] == true;
      s.ois = data['ois'] == true;
      s.awbLock = data['awbLock'] == true;
      final savedMode = data['exposureMode'];
      s.exposureMode = const ['manual', 'av', 'tv', 'auto'].contains(savedMode)
          ? savedMode as String
          : data['autoExposure'] == true ? 'auto' : 'manual';
      s.autoExposure = s.exposureMode != 'manual';
      if (const ['matrix', 'center', 'spot'].contains(data['metering'])) s.metering = data['metering'] as String;
      if (const ['afc', 'afs', 'mf'].contains(data['afMode'])) s.afMode = data['afMode'] as String;
      s.evIndex = data['evIndex'] as int? ?? 0;
      s.zoom = (data['zoom'] as num?)?.toDouble() ?? 1;
      showLevel = data['level'] != false;
      gridMode = _GridOverlayMode.values[(data['gridMode'] as int? ?? 0).clamp(0,2).toInt()];
      final seq = jsonDecode(prefs.getString(sequenceKey) ?? '{}') as Map;
      if (const ['default','single','custom','iso','focus','burst'].contains(seq['mode'])) {
        mode = seq['mode'] as String;
      }
      s.count = (seq['count'] as int? ?? 3).clamp(2,7).toInt();
      s.stops = (seq['stops'] as int? ?? 1).clamp(1,3).toInt();
      if (const [0,2,5].contains(seq['delay'])) s.delay = seq['delay'] as int;
      custom = seq['custom'] as String? ?? custom;
      isoCustom = seq['isoCustom'] as String? ?? isoCustom;
      focusCustom = seq['focusCustom'] as String? ?? focusCustom;
      if (s.focus != null && (!s.focus!.isFinite || s.focus! < 0 || s.focus! > 1)) {
        s.focus = null;
      }
      if (s.kelvin != null && (!s.kelvin!.isFinite || s.kelvin! < 2500 || s.kelvin! > 10000)) {
        s.kelvin = null;
      }
    } catch (_) {
      /* Corrupt preference fields must not prevent camera access. */
    }
  }

  Future<void> _gyroReset() async {
    try {
      await channel?.invokeMethod<void>('gyroReset');
      if (mounted) setState(() => gyroYawDeg = 0);
    } catch (e) {
      DiagnosticLog.event('camera', 'Gyro reset unavailable: $e');
      if (mounted) {
        setState(() {
          panoramaGuidance = false;
          status = 'Panorama guidance unavailable on this device';
        });
      }
    }
  }

  void _setPanoramaGuidance(bool v) {
    gyroTimer?.cancel();
    gyroTimer = null;
    panoramaGuidance = v;
    if (!v || channel == null) return;
    unawaited(_gyroReset());
    gyroTimer = Timer.periodic(const Duration(milliseconds: 120), (_) async {
      if (closed || !mounted) return;
      try {
        final pose = await channel!.invokeMapMethod<Object?, Object?>('gyro');
        final yaw = (pose?['yawDeg'] as num?)?.toDouble();
        final pitch = (pose?['pitchDeg'] as num?)?.toDouble() ?? 0;
        final roll = (pose?['rollDeg'] as num?)?.toDouble() ?? 0;
        if (yaw != null && yaw.isFinite && mounted) {
          setState(() {
            gyroYawDeg = yaw;
            gyroPitchDeg = pitch;
            gyroRollDeg = roll;
          });
        }
      } catch (_) {
        // Native gyro poll unsupported/failed; guidance disables itself
        // on reset failure above and polls stay quiet here.
      }
    });
  }

  Future<void> adjust() async {
    if (closed || busy) return;
    try {
      final requested = {...settings, 'grid': s.grid};
      await channel!.invokeMethod<void>('adjust', requested);
      if (closed) return;
      saveSettings();
    } catch (e) {
      if (mounted && !closed) setState(() => status = e.toString());
    }
  }

  void update(VoidCallback change) {
    setState(change);
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 120), adjust);
  }

  Future<void> shoot(List<int> times, List<int> isos, List<double>? focuses) async {
    if (busy || closed) return;
    debounce?.cancel();
    saveSettings();
    setState(() => busy = true);
    final activity = GlobalActivity.begin('Capturing photos');
    final clock = Stopwatch()..start();
    DiagnosticLog.event(
      'camera',
      'Capture ${widget.stack ? "stack" : "bracket"}: ISO ${s.iso}, times(ns)=$times, focus=${s.focus}',
    );
    try {
      await channel!.invokeMethod<void>('adjust', settings);
      final delay = effectiveCaptureDelay(s.delay);
      for (int t = delay; t > 0; t--) {
        if (closed) return;
        setState(() => status = 'Starting in $t…');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (closed) return;
      final dir = await (await captureRoot()).createTemp('angle-');
      if (closed) return;
      if (focuses != null) {
        await File('${dir.path}/focus-bracket').writeAsString('1', flush: true);
      }
      if (closed) return;
      setState(() => status = 'Saving ${times.length} ${s.format.toUpperCase()} frames • Hold steady');
      final files = await channel!.invokeListMethod<String>('capture', {
        ...settings,
        'times': times,
        'isos': isos,
        'directory': dir.path,
        'focusPositions': focuses,
        if (rawBracket) 'bracketEv': bracketOffsets,
      }).timeout(
        Duration(
          seconds: 45 +
              times.fold<int>(0, (a, b) => a + b) ~/ 1000000000 +
              (focuses == null ? 0 : 5 * focuses.length),
        ),
      );
      if (closed) return;
      final got = files?.length ?? 0;
      final expectedDir = dir.resolveSymbolicLinksSync();
      String? reason;
      if (files == null || got != times.length) {
        reason = 'count mismatch ($got/${times.length})';
      } else if (files.toSet().length != times.length) {
        reason = 'duplicate paths';
      } else {
        for (final p in files) {
          final f = File(p);
          if (!p.endsWith('.${s.format}')) {
            reason = 'unexpected output format';
            break;
          }
          if (!f.existsSync() || f.lengthSync() == 0) {
            reason = 'empty or missing file';
            break;
          }
          final actualParent = f.parent.resolveSymbolicLinksSync();
          if (actualParent != expectedDir) {
            reason = 'output parent mismatch';
            break;
          }
        }
      }
      if (reason != null) {
        throw StateError('Incomplete sequence ($got/${times.length}): $reason. Check saved captures.');
      }
      await File('${dir.path}/complete').writeAsString('${files!.length}', flush: true);
      DiagnosticLog.event(
        'camera',
        'Saved $got ${s.format} frames in ${clock.elapsedMilliseconds} ms (${files.map((p) => File(p).lengthSync()).fold<int>(0, (a, b) => a + b)} bytes)',
      );
      DiagnosticLog.resources();
      final warnings = <String>[];
      if (rawBracket) {
        for (var i = 1; i <= got; i++) {
          try {
            final record = jsonDecode(await File('${dir.path}/frame-$i.json').readAsString()) as Map;
            warnings.addAll(bracketWarnings(record, i));
          } catch (_) {
            warnings.add('Frame $i · Could not verify camera metadata');
          }
        }
        if (warnings.isNotEmpty) DiagnosticLog.event('camera', warnings.join(' | '));
      }
      if (mounted && !closed) {
        closeCamera();
        activity.close();
        if (warnings.isNotEmpty) {
          final use = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text('$got DNGs saved'),
              scrollable: true,
              content: Text('${warnings.join("\n")}\n\nColor or framing may vary. Originals are in Saved captures.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep only')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Import anyway')),
              ],
            ),
          );
          if (!mounted) return;
          if (use != true) {
            Navigator.pop(context);
            return;
          }
        }
        if (focuses != null) {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Focus bracket saved'),
              content: const Text(
                'Originals and lens metadata are in Saved captures. Focus stacking is not implemented yet; these photos will not be automatically imported into the HDR project.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Done'),
                ),
              ],
            ),
          );
          if (mounted) Navigator.pop(context);
        } else {
          Navigator.pop(context, files);
        }
      }
    } catch (e) {
      fail(e);
    } finally {
      activity.close();
    }
  }

  Widget _dial(String label, int value, int low, int high, int reset, ValueChanged<int> change, {bool iso = false}) {
    final stops = exposureStops(low, high, iso: iso);
    final index = stops.indexOf(closestStop(stops, value));
    void select(int i) => update(() => change(stops[i]));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(label)),
        IconButton(tooltip: 'Previous stop', icon: const Icon(Icons.remove),
          onPressed: busy || index == 0 ? null : () => select(index-1)),
        IconButton(tooltip: 'Next stop', icon: const Icon(Icons.add),
          onPressed: busy || index == stops.length-1 ? null : () => select(index+1)),
      ]),
      if (stops.length > 1) ResettableSlider(
        value: index.toDouble(), max: (stops.length-1).toDouble(),
        divisions: stops.length-1,
        defaultValue: stops.indexOf(closestStop(stops,reset)).toDouble(),
        semanticFormatterCallback: (_) => label,
        onChanged: busy ? null : (v) => select(v.round()),
      ),
    ]);
  }

  Widget _choices(
    String label,
    List<int> items,
    int current,
    String Function(int) title,
    ValueChanged<int> change,
  ) =>
      Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
          for (final i in items)
            ChoiceChip(
              label: Text(title(i)),
              selected: current == i,
              onSelected: busy ? null : (_) => update(() => change(i)),
            ),
        ],
      );

  ({List<int>? times, List<int>? isos, List<double>? focuses, int allowed}) _computeSequence(
    SensorLimits limits,
  ) {
    List<int>? times;
    List<int>? isos;
    List<double>? focuses;
    final allowed = math.min(widget.remaining, limits.maxFrames);
    try {
      if (rawBracket) {
        final issue = rawBurstCapabilityIssue(capabilities, s.awbMode);
        if (issue != null) throw ArgumentError(issue);
        times = limits.rawBurstTimes(s.iso, s.ns, bracketOffsets,
            evMin: evMin, evMax: evMax, evStep: evStep);
      } else if (mode == 'single') {
        times = [s.ns];
      } else if (mode == 'custom') {
        times = limits.customExposures(
          s.iso,
          s.ns,
          custom.split(',').map((v) => double.parse(v.trim())).toList(),
        );
      } else if (mode == 'focus') {
        focuses = limits.focusSequence(
          focusCustom.split(',').map((v) => double.parse(v.trim())).toList(),
        );
        times = List.filled(focuses.length, s.ns);
      } else if (mode == 'iso') {
        isos = isoCustom.split(',').map((v) => int.parse(v.trim())).toList();
        times = limits.isoSequence(isos, s.ns);
      } else {
        times = limits.exposures(
          iso: s.iso,
          baseNs: s.ns,
          count: s.count,
          stops: s.stops,
          stack: mode == 'burst' || widget.stack,
        );
      }
      if (times.length > allowed ||
          times.any((v) => v < limits.minNs || v > limits.maxNs)) {
        throw ArgumentError('Sequence exceeds remaining capacity.');
      }
      isos ??= List.filled(times.length, s.iso);
    } on ArgumentError {
      times = null;
    } on FormatException {
      times = null;
    }
    return (times: times, isos: isos, focuses: focuses, allowed: allowed);
  }

  void _resetControls(SensorLimits limits) {
    tapX = null;
    tapY = null;
    update(() {
      s.iso = closestStop(exposureStops(limits.minIso, limits.maxIso, iso:true),100);
      s.ns = closestStop(exposureStops(limits.minNs, limits.maxNs, iso:false),8000000);
      s.focus = null;
      s.autoExposure = false;
      s.exposureMode = 'manual';
      s.metering = 'matrix';
      s.afMode = 'afc';
      s.evIndex = 0;
      s.awbMode = awbModes.contains(1) || awbModes.isEmpty ? 1 : awbModes.first;
      s.awbLock = false;
      s.kelvin = null;
      s.tint = 0;
      s.aperture = null;
      s.torch = false;
      s.grid = false;
      s.quality = 100;
      s.zoom = 1;
      s.ois = false;
      focusReticle = null;
    });
  }

  /// Borderless reference-style top utility band: back at the left,
  /// utilities right. The exposure readout lives on the feed-bottom
  /// strip (_buildReadoutStrip) and the mode switch behind the mode
  /// pill in the dock, so this band never competes with either.
  Widget _buildTopHud(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(
          children: [
            _HudIconButton(
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onPressed: busy ? null : () => Navigator.maybePop(context),
            ),
            const Spacer(),
            if (supports('torch'))
              _HudIconButton(
                icon: s.torch ? Icons.flashlight_on : Icons.flashlight_off,
                tooltip: 'Torch',
                active: s.torch,
                onPressed: busy ? null : () => update(() => s.torch = !s.torch),
              ),
            _HudIconButton(
              icon: Icons.grid_on,
              tooltip: 'Composition grid',
              active: s.grid,
              onPressed: busy ? null : () => update(() => s.grid = !s.grid),
            ),
            if (supports('ois'))
              _HudIconButton(
                icon: Icons.vibration,
                tooltip: s.ois
                    ? 'Optical stabilization on'
                    : 'Optical stabilization off',
                active: s.ois,
                onPressed: busy ? null : () => update(() => s.ois = !s.ois),
              ),
            _HudIconButton(
              icon: Icons.bar_chart,
              tooltip: 'Histogram inset',
              active: _histogramInset,
              onPressed: () =>
                  setState(() => _histogramInset = !_histogramInset),
            ),
            _HudIconButton(
              icon: Icons.info_outline,
              tooltip: 'Camera details',
              onPressed: sensor == null ? null : _showCameraDetails,
            ),
            _HudIconButton(
              icon: Icons.tune,
              tooltip: controlsExpanded ? 'Hide controls' : 'Show controls',
              active: controlsExpanded,
              onPressed: () =>
                  setState(() => controlsExpanded = !controlsExpanded),
            ),
          ],
        ),
      ),
    );
  }

  void _showCameraDetails() {
    final limits = sensor;
    if (limits == null) return;
    final details = _selectedLensDetails();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Camera details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (details != null) Text(details),
            Text(
              supports('ois')
                  ? 'Optical stabilization available on this lens'
                  : 'OIS control unavailable on this lens',
            ),
            Text(
              'Sensor ISO ${limits.minIso}-${limits.maxIso} · '
              'exposure ${shutterLabel(limits.minNs)}–${shutterLabel(limits.maxNs)}',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  /// Feed-bottom parameter strip (reference-style): large values with
  /// A/M badges. Tapping a parameter expands the dock to its tab.
  Widget _buildReadoutStrip() {
    final modeAuto = mode == 'single' && s.autoExposure;
    String badge(bool auto) => auto ? 'A' : 'M';
    final wbShort = s.kelvin != null
        ? '${s.kelvin!.round()}K'
        : const {
            1: 'AWB',
            2: 'INCAND',
            3: 'FLUOR',
            4: 'WARM',
            5: 'DAY',
            6: 'CLOUD',
            7: 'TWILIGHT',
            8: 'SHADE',
          }[s.awbMode] ??
            'WB ${s.awbMode}';
    final params = <(String, String, String, _CameraToolTab)>[
      (
        '${s.iso}',
        'ISO',
        badge(modeAuto &&
            (s.exposureMode == 'tv' || s.exposureMode == 'auto')),
        _CameraToolTab.exposure,
      ),
      (
        shutterLabel(s.ns),
        'Shutter',
        badge(modeAuto &&
            (s.exposureMode == 'av' || s.exposureMode == 'auto')),
        _CameraToolTab.exposure,
      ),
      (
        (s.evIndex * evStep).toStringAsFixed(2),
        'EV',
        badge(modeAuto),
        _CameraToolTab.exposure,
      ),
      (
        s.focus == null
            ? (s.afMode == 'mf' ? 'MF' : s.afMode == 'afs' ? 'AF-S' : 'AF-C')
            : '${(s.focus! * 100).round()}%',
        'Focus',
        badge(s.focus == null),
        _CameraToolTab.focus,
      ),
      (
        wbShort,
        'WB',
        badge(s.kelvin == null),
        _CameraToolTab.color,
      ),
    ];
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0),
              Colors.black.withValues(alpha: 0.62),
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
          child: Material(
            type: MaterialType.transparency,
            child: Row(
            children: [
              for (final (value, label, mark, tab) in params)
                Expanded(
                  child: InkWell(
                    onTap: busy
                        ? null
                        : () => setState(() {
                              activeTab = tab;
                              controlsExpanded = true;
                            }),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            value,
                            maxLines: 1,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.8)),
                              ),
                              child: Text(
                                mark,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 8,
                                  height: 1,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              label,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11,
                              ),
                            ),
                          ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  /// Physical-lens zoom pill over the feed, shown only when the device
  /// reports at least two distinct rear logical cameras.
  Widget _buildZoomPill() {
    final options = rearZoomOptions(camerasAvailable);
    if (options.length < 2) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 72,
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Material(
              type: MaterialType.transparency,
              child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in options)
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: busy || option.id == s.cameraId
                        ? null
                        : () => unawaited(switchCamera(option.id)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 9),
                      decoration: BoxDecoration(
                        color: option.id == s.cameraId
                            ? Colors.white.withValues(alpha: 0.18)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        option.label,
                        style: TextStyle(
                          color: option.id == s.cameraId
                              ? StudioColors.accentPrimaryHover
                              : Colors.white.withValues(alpha: 0.85),
                          fontSize: 14,
                          fontWeight: option.id == s.cameraId
                              ? FontWeight.w700
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }

  /// Flip-camera circular button over the feed (cycles logical cameras).
  Widget _buildFlipCameraButton() => Positioned(
        left: 12,
        bottom: 76,
        child: Material(
          color: Colors.black.withValues(alpha: 0.55),
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: 'Switch camera',
            icon: const Icon(Icons.flip_camera_android, color: Colors.white),
            onPressed: busy || camerasAvailable.length < 2
                ? null
                : () {
                    final index = camerasAvailable
                        .indexWhere((c) => c['id'] == s.cameraId);
                    final next = camerasAvailable[
                        (index + 1) % camerasAvailable.length];
                    unawaited(switchCamera(next['id'] as String));
                  },
          ),
        ),
      );

  Widget _buildLastCaptureThumb() {
    final path = lastCapturePath;
    final Widget content = path == null || path.toLowerCase().endsWith('.dng')
        ? const Icon(Icons.photo_library_outlined,
            color: Colors.white70, size: 26)
        : ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(
              File(path),
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => const Icon(
                Icons.photo_library_outlined,
                color: Colors.white70,
                size: 26,
              ),
            ),
          );
    return Tooltip(
      message: 'Saved captures',
      child: Material(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: busy
              ? null
              : () => unawaited(
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            SavedCaptures(capacity: widget.remaining),
                      ),
                    ).then((_) => _refreshLastCapture()),
                  ),
          child: SizedBox(width: 56, height: 56, child: content),
        ),
      ),
    );
  }

  Future<void> _refreshLastCapture() async {
    try {
      final root = await captureRoot();
      File? bestJpg;
      DateTime? bestJpgTime;
      File? bestAny;
      DateTime? bestAnyTime;
      for (final dir in root.listSync(followLinks: false).whereType<Directory>()) {
        for (final file in dir.listSync(followLinks: false).whereType<File>()) {
          final path = file.path.toLowerCase();
          if (!path.endsWith('.jpg') && !path.endsWith('.dng')) continue;
          final modified = file.lastModifiedSync();
          if (bestAnyTime == null || modified.isAfter(bestAnyTime)) {
            bestAny = file;
            bestAnyTime = modified;
          }
          if (path.endsWith('.jpg') &&
              (bestJpgTime == null || modified.isAfter(bestJpgTime))) {
            bestJpg = file;
            bestJpgTime = modified;
          }
        }
      }
      if (mounted) {
        setState(() => lastCapturePath = (bestJpg ?? bestAny)?.path);
      }
    } catch (_) {
      // No captures yet / directory unavailable: thumbnail shows library icon.
    }
  }

  String? _selectedLensDetails() {
    final lens = cameraCapabilities?.lens;
    if (lens == null) return null;
    final details = <String>[];
    final physicalIds = lens['physicalCameraIds'];
    if (physicalIds is List && physicalIds.isNotEmpty) {
      details.add('${physicalIds.length} physical modules');
    }
    final type = lens['deviceType'];
    if (type is String && type.isNotEmpty) {
      final label = type.split('.').last
          .replaceAll('builtIn', '')
          .replaceAll('Camera', '');
      if (label.isNotEmpty) details.add(label);
    }
    final focal = lens['focalLengthsMm'];
    if (focal is List) {
      final values = focal.whereType<num>().map((v) => v.toDouble()).toList();
      if (values.isNotEmpty) {
        details.add(values.map((v) => '${v.toStringAsFixed(1)} mm').join('/'));
      }
    }
    final apertures = lens['apertures'];
    if (apertures is List) {
      final values = apertures.whereType<num>().map((v) => v.toDouble()).toList();
      if (values.isNotEmpty) {
        details.add(values.map((v) => 'f/${v.toStringAsFixed(1)}').join('/'));
      }
    } else if (lens['aperture'] is num) {
      details.add('f/${(lens['aperture'] as num).toStringAsFixed(1)}');
    }
    final width = lens['pixelWidth'];
    final height = lens['pixelHeight'];
    if (width is num && height is num && width > 0 && height > 0) {
      details.add('${width.toInt()}×${height.toInt()}');
    } else {
      final activeWidth = lens['activeWidth'];
      final activeHeight = lens['activeHeight'];
      if (activeWidth is num && activeHeight is num &&
          activeWidth > 0 && activeHeight > 0) {
        details.add('${activeWidth.toInt()}×${activeHeight.toInt()}');
      }
    }
    final focus = lens['minimumFocusDiopters'];
    if (focus is num && focus > 0) {
      details.add('min focus ${(100 / focus).round()} cm');
    }
    return details.isEmpty ? null : details.join(' · ');
  }

  Widget _buildToolTabContent(SensorLimits limits, int allowed) {
    switch (activeTab) {
      case _CameraToolTab.exposure:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButton<String>(
              isExpanded: true, value: s.cameraId,
              items: [for (final lens in camerasAvailable)
                DropdownMenuItem<String>(value: lens['id'] as String,
                  child: Text(lens['label'].toString(), overflow: TextOverflow.ellipsis))],
              onChanged: busy || camerasAvailable.length < 2 ? null :
                (id) { if (id != null) unawaited(switchCamera(id)); },
            ),
            if (s.format == 'jpg' && (camerasAvailable.cast<Map>().firstWhere(
              (lens) => lens['id'] == s.cameraId,
              orElse: () => <Object?, Object?>{},
            )['physicalCameras'] as List? ?? const [])
                .whereType<Map>().any((module) => module['supportsManualControls'] == true))
              Builder(builder: (context) {
                final modules = (camerasAvailable.cast<Map>().firstWhere(
                  (lens) => lens['id'] == s.cameraId,
                  orElse: () => <Object?, Object?>{},
                )['physicalCameras'] as List).whereType<Map>()
                    .where((module) => module['supportsManualControls'] == true).toList();
                return DropdownButton<String?>(
                  isExpanded: true,
                  value: s.physicalCameraId,
                  hint: const Text('Logical camera (automatic lens)'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Automatic / logical camera'),
                    ),
                    for (final module in modules)
                      DropdownMenuItem<String?>(
                        value: module['id'] as String,
                        child: Text(module['label'].toString(),
                          overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: busy ? null : switchPhysicalCamera,
                );
              }),
            if (s.format == 'dng' && (camerasAvailable.cast<Map>().firstWhere(
              (lens) => lens['id'] == s.cameraId,
              orElse: () => <Object?, Object?>{},
            )['physicalCameras'] as List? ?? const []).isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text('Physical lens routing is available in JPEG mode. RAW DNG uses the logical camera.',
                  style: TextStyle(fontSize: 11, color: StudioColors.textSecondary)),
              ),
            if (supports('ois'))
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Optical stabilization (OIS)'),
                value: s.ois,
                onChanged: busy ? null : (v) => update(() => s.ois = v),
              ),
            if (mode == 'single') ...[
              DropdownButtonFormField<String>(
                key: ValueKey('exposureMode-${s.exposureMode}'),
                initialValue: s.exposureMode,
                decoration: const InputDecoration(labelText: 'Exposure mode', isDense: true),
                items: [
                  const DropdownMenuItem(value: 'manual', child: Text('Manual')),
                  if (supports('apertureControl'))
                    const DropdownMenuItem(value: 'av', child: Text('Aperture priority')),
                  if (supports('autoExposure')) ...const [
                    DropdownMenuItem(value: 'tv', child: Text('Shutter priority')),
                    DropdownMenuItem(value: 'auto', child: Text('Program auto')),
                  ],
                ],
                onChanged: busy ? null : (v) => update(() => _setExposureMode(v!)),
              ),
              if (s.exposureMode != 'auto')
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: busy ? null : _autoExposeSnapshot,
                    icon: const Icon(Icons.exposure_outlined),
                    label: const Text('Meter auto-exposure'),
                  ),
                ),
              if (actualExposure != null)
                Text('Metered: $actualExposure',
                  style: const TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
              DropdownButtonFormField<String>(
                key: ValueKey('metering-${s.metering}'),
                initialValue: s.metering,
                decoration: const InputDecoration(labelText: 'Metering pattern', isDense: true),
                items: const [
                  DropdownMenuItem(value: 'matrix', child: Text('Matrix')),
                  DropdownMenuItem(value: 'center', child: Text('Center-weighted')),
                  DropdownMenuItem(value: 'spot', child: Text('Spot')),
                ],
                onChanged: busy ? null : (v) => update(() => s.metering = v!),
              ),
            ],
            if (mode == 'single' && s.autoExposure) ...[
              if (evMax > evMin && evStep > 0)
                ResettableSlider(
                  defaultValue: 0,
                  value: s.evIndex.toDouble(),
                  min: evMin.toDouble(),
                  max: evMax.toDouble(),
                  divisions: evMax - evMin,
                  label: '${(s.evIndex * evStep).toStringAsFixed(1)} EV',
                  onChanged: busy
                      ? null
                      : (v) => update(() => s.evIndex = v.round()),
                ),
              Text('Exposure compensation ${(s.evIndex * evStep).toStringAsFixed(1)} EV'),
            ] else ...[
              _dial('ISO ${s.iso}', s.iso, limits.minIso, limits.maxIso, 100, (v) => s.iso = v, iso: true),
              _dial(
                'Shutter  ${shutterLabel(s.ns)}',
                s.ns,
                limits.minNs,
                limits.maxNs,
                8000000,
                (v) => s.ns = v,
              ),
            ],
            if (maxZoom > 1) ...[
              Text('Digital zoom ${s.zoom.toStringAsFixed(2)}×'),
              ResettableSlider(
                defaultValue: 1,
                min: 1,
                max: maxZoom,
                value: s.zoom,
                onChanged: busy ? null : (v) => update(() => s.zoom = v),
              ),
            ] else if (s.format == 'dng')
              const Text(
                'RAW uses full sensor; digital zoom disabled.',
                style: TextStyle(fontSize: 12, color: StudioColors.textSecondary),
              ),
            if (apertures.length > 1 && supports('apertureControl'))
              DropdownButton<double>(
                isExpanded: true, value: s.aperture ?? 0.0,
                items: [
                  const DropdownMenuItem(value: 0.0, child: Text('Aperture · Camera default')),
                  for (final f in apertures)
                    DropdownMenuItem(value: f, child: Text('Aperture · f/${f.toStringAsFixed(2)}')),
                ],
                onChanged: busy ? null : (v) => update(() => s.aperture = v == 0 ? null : v),
              )
            else
              Text(apertures.length != 1 ? 'Aperture unavailable' :
                'Fixed aperture · f/${apertures.first.toStringAsFixed(2)}'),
          ],
        );

      case _CameraToolTab.focus:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<String>(
              key: ValueKey('afMode-${s.afMode}'),
              initialValue: s.afMode,
              decoration: const InputDecoration(labelText: 'Focus mode', isDense: true),
              items: [
                const DropdownMenuItem(value: 'afc', child: Text('AF continuous')),
                const DropdownMenuItem(value: 'afs', child: Text('AF single')),
                DropdownMenuItem(
                  value: 'mf', enabled: limits.focus,
                  child: Text(limits.focus ? 'Manual focus' : 'Manual focus (unsupported)')),
              ],
              onChanged: busy ? null : (v) => update(() => _setAfMode(v!)),
            ),
            if (!limits.focus)
              const Text('Manual focus not reported by this sensor.')
            else ...[
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Manual focus'),
                value: s.focus != null,
                onChanged: busy
                    ? null
                    : (v) {
                        update(() {
                          s.focus = v ? 0.5 : null;
                          s.afMode = v ? 'mf' : 'afc';
                          _focusOptionsOpen = v;
                        });
                        if (v) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted && !closed) _focusNode.requestFocus();
                          });
                        } else {
                          _focusNode.unfocus();
                        }
                      },
              ),
              if (s.focus != null) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Focus plane (Near → Far)'),
                    Text('${(s.focus! * 100).round()}%'),
                  ],
                ),
                ResettableSlider(
                  defaultValue: 0.5,
                  focusNode: _focusNode,
                  value: s.focus!,
                  label: 'Near to far',
                  onChanged: busy ? null : (v) => update(() => s.focus = v),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    ActionChip(
                      label: const Text('Near'),
                      onPressed: busy ? null : () => update(() => s.focus = 0.0),
                    ),
                    ActionChip(
                      label: const Text('Mid 50%'),
                      onPressed: busy ? null : () => update(() => s.focus = 0.5),
                    ),
                    ActionChip(
                      label: const Text('Far'),
                      onPressed: busy ? null : () => update(() => s.focus = 1.0),
                    ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 8),
            const Text('Overlay guides'),
            Wrap(
              spacing: 8,
              children: [
                for (final g in _GridOverlayMode.values)
                  ChoiceChip(
                    label: Text(switch (g) {
                      _GridOverlayMode.thirds => 'Rule of thirds',
                      _GridOverlayMode.golden => 'Golden ratio',
                      _GridOverlayMode.crosshair => 'Center crosshair',
                    }),
                    selected: gridMode == g,
                    onSelected: (_) => update(() {
                      gridMode = g;
                      s.grid = true;
                    }),
                  ),
              ],
            ),
            SwitchListTile.adaptive(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Horizon level indicator'),
              value: showLevel,
              onChanged: (v) => update(() => showLevel = v),
            ),
          ],
        );

      case _CameraToolTab.color:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (awbModes.length > 1)
              DropdownButtonFormField<int>(
                initialValue: s.awbMode,
                decoration: const InputDecoration(labelText: 'White balance', isDense: true),
                items: [
                  for (final wb in awbModes)
                    DropdownMenuItem(
                      value: wb,
                      child: Text(
                        const {
                              1: 'Auto',
                              2: 'Incandescent',
                              3: 'Fluorescent',
                              4: 'Warm fluorescent',
                              5: 'Daylight',
                              6: 'Cloudy',
                              7: 'Twilight',
                              8: 'Shade',
                            }[wb] ??
                            'Mode $wb',
                      ),
                    ),
                ],
                onChanged: busy ? null : (v) => update(() => s.awbMode = v!),
              ),
            if (supports('kelvin')) ...[
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Manual Kelvin / Tint'),
                value: s.kelvin != null,
                onChanged: busy ? null : (v) => update(() => s.kelvin = v ? 5500 : null),
              ),
              if (s.kelvin != null) ...[
                Text('Temperature ${s.kelvin!.round()} K'),
                ResettableSlider(
                  defaultValue: 5500,
                  min: 2500,
                  max: 10000,
                  value: s.kelvin!,
                  onChanged: busy ? null : (v) => update(() => s.kelvin = v),
                ),
                Text('Tint ${s.tint.round()}'),
                ResettableSlider(
                  defaultValue: 0,
                  min: -100,
                  max: 100,
                  value: s.tint,
                  onChanged: busy ? null : (v) => update(() => s.tint = v),
                ),
              ],
            ],
            if (supports('awbLock') && s.kelvin == null)
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('White balance lock'),
                value: s.awbLock,
                onChanged: busy ? null : (v) => update(() => s.awbLock = v),
              ),
            if (Platform.isAndroid && s.format == 'jpg') ...[
              Text('JPEG quality ${s.quality}%'),
              ResettableSlider(
                defaultValue: 100,
                min: 1,
                max: 100,
                divisions: 99,
                value: s.quality.toDouble(),
                onChanged: busy ? null : (v) => update(() => s.quality = v.round()),
              ),
            ],
          ],
        );

      case _CameraToolTab.bracket:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<String>(
              initialValue: mode,
              decoration: const InputDecoration(labelText: 'Capture mode', isDense: true),
              items: [
                if (allowed >= (widget.stack ? 2 : 3))
                  const DropdownMenuItem(value: 'default', child: Text('Project bracket / stack')),
                const DropdownMenuItem(value: 'single', child: Text('Single photo')),
                if (allowed >= 2 && supports('focusBracket'))
                  const DropdownMenuItem(value: 'focus', child: Text('Focus bracket')),
                if (allowed >= 2) ...const [
                  DropdownMenuItem(value: 'burst', child: Text('Manual burst')),
                  DropdownMenuItem(value: 'custom', child: Text('Custom EV bracket')),
                  DropdownMenuItem(value: 'iso', child: Text('ISO bracket')),
                ],
              ],
              onChanged: busy
                  ? null
                  : (v) => update(() {
                        mode = v!;
                        if (mode != 'single') { s.autoExposure = false; s.exposureMode = 'manual'; }
                        if (mode == 'burst' && (s.count < 2 || s.count > allowed)) {
                          s.count = 2;
                        }
                        if (mode == 'default' &&
                            !widget.stack &&
                            (s.count.isEven || s.count < 3 || s.count > allowed)) {
                          s.count = 3;
                        }
                      }),
            ),
            const SizedBox(height: 8),
            if (rawBracket && supports('rawBurst'))
              Text(evStep > 0 && evMax > evMin
                  ? '${supports('ois') ? (s.ois ? 'OIS on' : 'OIS off') : 'OIS unavailable'} · fixed ISO · EV rounded to ${evStep.toStringAsFixed(2)} within ${(evMin*evStep).toStringAsFixed(1)}…${(evMax*evStep).toStringAsFixed(1)}. Shutter limited by sensor.'
                  : '${supports('ois') ? (s.ois ? 'OIS on' : 'OIS off') : 'OIS unavailable'} · fixed ISO · shutter limited by sensor.',
                style: Theme.of(context).textTheme.bodySmall),
            if (mode == 'default' || mode == 'burst')
              _choices(
                'Frames',
                [
                  for (int i = widget.stack || mode == 'burst' ? 2 : 3;
                      i <= allowed && i <= 7;
                      i += widget.stack || mode == 'burst' ? 1 : 2)
                    i,
                ],
                s.count,
                (v) => '$v',
                (v) => s.count = v,
              ),
            if (mode == 'default' && !widget.stack)
              _choices('Spacing', [1, 2, 3], s.stops, (v) => '$v EV', (v) => s.stops = v),
            _choices('Timer', [0, 2, 5], s.delay, (v) => v == 0 ? 'Off' : '$v s', (v) => s.delay = v),
            SwitchListTile.adaptive(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Panorama gyro guidance'),
              subtitle: const Text('Live yaw vs step target while framing a sweep; zero resets the reference angle'),
              value: panoramaGuidance,
              onChanged: busy
                  ? null
                  : (v) => update(() => _setPanoramaGuidance(v)),
            ),
            if (panoramaGuidance) ...[
              _choices('Step', [15, 30, 45], panoramaStepDeg, (v) => '$v°', (v) => panoramaStepDeg = v),
              TextButton(
                onPressed: busy ? null : () => unawaited(_gyroReset()),
                child: const Text('Reset yaw zero'),
              ),
            ],
            if (mode == 'custom')
              TextFormField(
                initialValue: custom,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'EV offsets (comma separated)'),
                onChanged: (v) => update(() => custom = v),
              ),
            if (mode == 'iso')
              TextFormField(
                initialValue: isoCustom,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'ISO values (comma separated)'),
                onChanged: (v) => update(() => isoCustom = v),
              ),
            if (mode == 'focus')
              TextFormField(
                initialValue: focusCustom,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'Focus positions (0..1)'),
                onChanged: (v) => update(() => focusCustom = v),
              ),
          ],
        );

      case _CameraToolTab.scopes:
        if (channel == null) {
          return const Text('Preview channel not connected.');
        }
        return PreviewMonitor(channel: channel!, enabled: !busy && !closed);
    }
  }

  Widget _buildDock(SensorLimits limits, {required bool compact}) {
    final seq = _computeSequence(limits);
    final summary = seq.times == null
        ? rawBracket
            ? rawBurstCapabilityIssue(capabilities, s.awbMode) ??
                'Check EV values and frame count. Each shutter time must be distinct after clamping.'
            : 'Invalid sequence. Check exposure, spacing, focus, or frame count.'
        : (mode == 'single' && s.autoExposure)
            ? (s.exposureMode == 'av'
                ? 'Aperture priority · auto shutter'
                : s.exposureMode == 'tv'
                    ? 'Shutter priority · auto ISO'
                    : 'Automatic single exposure')
            : List.generate(
                seq.times!.length,
                (idx) =>
                    '${shutterLabel(seq.times![idx])} · ISO ${seq.isos![idx]}${seq.focuses == null ? '' : ' · ${(seq.focuses![idx] * 100).round()}%'}',
              ).join(' | ');
    // Pill always shows the exposure mode (the drive mode name, e.g.
    // DEFAULT, read as a mode in device screenshots).
    final modeLabel = switch (s.exposureMode) {
      'av' => 'AV',
      'tv' => 'TV',
      'auto' => 'AUTO',
      _ => 'MANUAL',
    };

    return Material(
      color: StudioColors.surfaceBgDeep.withValues(alpha: 0.92),
      child: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: StudioColors.surfaceBorder)),
          ),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controlsExpanded) ...[
                SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final tab in _CameraToolTab.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(switch (tab) {
                            _CameraToolTab.exposure => 'Exposure',
                            _CameraToolTab.focus => 'Focus & Grid',
                            _CameraToolTab.color => 'WB & Color',
                            _CameraToolTab.bracket => 'Bracket',
                            _CameraToolTab.scopes => 'Scopes',
                          }),
                          selected: activeTab == tab,
                          onSelected: (_) => setState(() {
                            activeTab = tab;
                            controlsExpanded = true;
                          }),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Reset camera controls',
                      icon: const Icon(Icons.restart_alt, size: 20),
                      onPressed: busy ? null : () => _resetControls(limits),
                    ),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final (label, tab) in [
                    ('ISO ${s.iso}', _CameraToolTab.exposure),
                    (shutterLabel(s.ns), _CameraToolTab.exposure),
                    ('ƒ/${s.aperture?.toStringAsFixed(1) ?? '—'}', _CameraToolTab.exposure),
                    if (s.autoExposure)
                      ('EV ${(s.evIndex * evStep).toStringAsFixed(1)}', _CameraToolTab.exposure),
                    (s.kelvin != null ? '${s.kelvin!.round()}K' : 'AWB', _CameraToolTab.color),
                    (s.metering == 'matrix' ? 'Matrix' : s.metering == 'center' ? 'Center' : 'Spot', _CameraToolTab.exposure),
                    (s.afMode == 'mf' ? 'MF' : s.afMode == 'afs' ? 'AF-S' : 'AF-C', _CameraToolTab.focus),
                    (mode == 'single' ? 'Single' : mode == 'burst' ? 'Burst' : mode, _CameraToolTab.bracket),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        label: Text(label),
                        onPressed: busy ? null : () => setState(() {
                          activeTab = tab;
                          controlsExpanded = true;
                        }),
                      ),
                    ),
                ]),
              ),
              ],
              if (controlsExpanded) ...[
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: compact ? 190 : 250),
                  child: SingleChildScrollView(
                    child: _buildToolTabContent(limits, seq.allowed),
                  ),
                ),
              ],
              if (controlsExpanded)
                ExpansionTile(
                dense: true,
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('Camera details',
                  style: TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
                children: [
                  if (_selectedLensDetails() case final details?)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(details,
                        style: const TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      supports('ois')
                          ? 'Optical stabilization available on this lens'
                          : 'OIS control unavailable on this lens',
                      style: const TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Sensor ISO ${limits.minIso}-${limits.maxIso} · exposure ${shutterLabel(limits.minNs)}–${shutterLabel(limits.maxNs)}',
                      style: const TextStyle(fontSize: 12, color: StudioColors.textSecondary)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.center,
                child: buildModePill(
                  label: '$modeLabel · ${s.format.toUpperCase()}',
                  open: modeSwitchOpen,
                  onTap: busy
                      ? null
                      : () => setState(() => modeSwitchOpen = !modeSwitchOpen),
                ),
              ),
              if (modeSwitchOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Align(
                    alignment: Alignment.center,
                    child: IgnorePointer(
                      ignoring: busy,
                      child: buildExposureSwitch(
                        selected:
                            mode == 'single' ? s.exposureMode : 'manual',
                        busy: busy,
                        single: mode == 'single',
                        avEnabled: supports('apertureControl'),
                        tvAutoEnabled: supports('autoExposure'),
                        onChanged: (m) => update(() => _setExposureMode(m)),
                      ),
                    ),
                  ),
                ),
              if (seq.times == null || controlsExpanded) ...[
                const SizedBox(height: 8),
                Text(
                  summary,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: seq.times == null
                        ? StudioColors.accentDanger
                        : StudioColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              SizedBox(
                height: 88,
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _buildLastCaptureThumb(),
                    ),
                    Align(
                      alignment: Alignment.center,
                      child: buildCaptureShutter(
                        busy: busy,
                        enabled: seq.times != null && seq.isos != null,
                        count: seq.times?.length ?? 0,
                        onPressed: () =>
                            shoot(seq.times!, seq.isos!, seq.focuses),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(title: const Text('Pro Camera')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error!, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _retryCamera,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry camera'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.maybePop(context),
                  child: const Text('Back'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    Widget previewLayerFor(Size feedSize) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (details) {
        if (!mounted || closed || sensor == null) return;
        try {
          // localPosition is relative to this detector, whose bounds are
          // exactly the fitted feed rect (see previewRegion), so tap
          // normalization and the reticle share the feed's coordinate
          // space — not the full screen behind the HUD/dock overlays.
          final local = details.localPosition;
          final tap = normalizedTap(
              local.dx, local.dy, feedSize.width, feedSize.height);
          if (tap != null) {
            tapX = tap.$1;
            tapY = tap.$2;
          }
          setState(() => focusReticle = clampToPreview(local, feedSize));
          if (sensor!.focus && tap != null) {
            update(() => s.focus = tap.$1);
          } else if (tap != null) {
            adjust();
          }
        } catch (e) {
          DiagnosticLog.event('camera', 'Tap-to-focus failed: $e');
          if (mounted) setState(() => status = 'Tap focus unavailable');
        }
      },
      child: SizedBox.fromSize(
        size: feedSize,
        child: ClipRect(
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.hardEdge,
          children: [
            // The platform preview needs no touches (all interaction is
            // Dart-side); transparent hit-testing keeps touch dispatch
            // away from the TextureView platform view entirely.
            Platform.isAndroid
                ? AndroidView(key: ValueKey(generation), viewType: view, onPlatformViewCreated: connect, hitTestBehavior: PlatformViewHitTestBehavior.transparent)
                : UiKitView(key: ValueKey(generation), viewType: view, onPlatformViewCreated: connect, hitTestBehavior: PlatformViewHitTestBehavior.transparent),
            if (s.grid)
              IgnorePointer(
                child: CustomPaint(painter: _CompositionGrid(mode: gridMode)),
              ),
            if (showLevel)
              IgnorePointer(
                child: CustomPaint(painter: _HorizonLevelPainter(rollDeg: gyroRollDeg, pitchDeg: gyroPitchDeg)),
              ),
            if (_histogramInset && sensor != null && channel != null)
              Positioned(
                left: 12,
                top: 12,
                child: PreviewHistogramInset(
                  channel: channel!,
                  enabled: !busy && !closed,
                  onTap: () => setState(() {
                    activeTab = _CameraToolTab.scopes;
                    controlsExpanded = true;
                  }),
                ),
              ),
            if (sensor != null) _buildReadoutStrip(),
            if (sensor != null) _buildZoomPill(),
            if (sensor != null && camerasAvailable.length >= 2)
              _buildFlipCameraButton(),
            if (focusReticle != null)
              buildFocusReticle(clampToPreview(focusReticle!, feedSize)),
            if (actualExposure != null) buildActualExposureChip(actualExposure!),
            if (panoramaGuidance)
              Positioned(
                left: 12,
                top: _histogramInset ? 84 : 12,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Builder(builder: (context) {
                        final cue = panoramaCue(gyroYawDeg, panoramaStepDeg.toDouble(), 0);
                        return Text(
                          cue.overshoot
                              ? 'Yaw ${cue.progressDeg.toStringAsFixed(0)}° — passed next step, move back'
                              : 'Yaw ${cue.progressDeg.toStringAsFixed(0)}° · next in ${cue.toNextDeg.toStringAsFixed(0)}°',
                          style: TextStyle(
                            fontSize: 12,
                            color: cue.overshoot ? Colors.orangeAccent : Colors.white,
                          ),
                        );
                      }),
                    ),
                  ),
                ),
              ),
            if (sensor == null)
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Text(status),
                  ),
                ),
              ),
              ],
            ),
          ),
        ),
      ),
    );

    // Feed aspect from the negotiated session (sensor-native landscape
    // sizes are rotated to portrait by the platform transform).
    final session = cameraCapabilities?.session;
    final feedAspect = landscape
        ? (session?.previewWidth ?? 4) / (session?.previewHeight ?? 3)
        : (session?.previewHeight ?? 3) / (session?.previewWidth ?? 4);
    Widget previewRegion() => LayoutBuilder(
          builder: (context, cons) {
            final size = fitPreviewSize(cons.biggest, feedAspect);
            if (size.width <= 0 || size.height <= 0) {
              return const SizedBox.shrink();
            }
            return Align(
              alignment: Alignment.center,
              child: previewLayerFor(size),
            );
          },
        );

    // In-flow layout: HUD, preview region, and dock are siblings that
    // partition the screen — nothing overlays the feed, so the grid,
    // reticle, and tap coordinates are bounded by the preview rect.
    return Scaffold(
      backgroundColor: Colors.black,
      body: landscape
          ? Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Column(
                    children: [
                      _buildTopHud(context),
                      Expanded(child: previewRegion()),
                    ],
                  ),
                ),
                if (sensor != null)
                  SizedBox(
                    width: 340,
                    child: _buildDock(sensor!, compact: false),
                  ),
              ],
            )
          : Column(
              children: [
                _buildTopHud(context),
                Expanded(child: previewRegion()),
                if (sensor != null) _buildDock(sensor!, compact: true),
              ],
            ),
    );
  }
}

class _HudIconButton extends StatelessWidget {
  const _HudIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? StudioColors.accentPrimary.withValues(alpha: 0.25)
            : Colors.transparent,
        shape: CircleBorder(
          side: BorderSide(
            color: active
                ? StudioColors.accentPrimary
                : Colors.transparent,
          ),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              icon,
              size: 24,
              color: active
                  ? StudioColors.accentPrimaryHover
                  : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _CompositionGrid extends CustomPainter {
  const _CompositionGrid({required this.mode});

  final _GridOverlayMode mode;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0x88FFFFFF)
      ..strokeWidth = 1;
    switch (mode) {
      case _GridOverlayMode.thirds:
        for (final f in [1 / 3, 2 / 3]) {
          canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), paint);
          canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), paint);
        }
      case _GridOverlayMode.golden:
        for (final f in [0.382, 0.618]) {
          canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), paint);
          canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), paint);
        }
      case _GridOverlayMode.crosshair:
        final cx = size.width / 2;
        final cy = size.height / 2;
        canvas.drawLine(Offset(cx - 18, cy), Offset(cx + 18, cy), paint);
        canvas.drawLine(Offset(cx, cy - 18), Offset(cx, cy + 18), paint);
    }
  }

  @override
  bool shouldRepaint(_CompositionGrid oldDelegate) => oldDelegate.mode != mode;
}

class _HorizonLevelPainter extends CustomPainter {
  const _HorizonLevelPainter({this.rollDeg = 0, this.pitchDeg = 0});
  final double rollDeg, pitchDeg;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = StudioColors.accentPrimary.withValues(alpha: 0.72)
      ..strokeWidth = 1.5;
    final cy = size.height / 2 + pitchDeg.clamp(-20.0, 20.0) * 2;
    final cx = size.width / 2;
    canvas.save();
    canvas.translate(cx, cy);
    canvas.rotate(rollDeg * 0.01745329252);
    final extent = math.max(44.0, size.width * 0.24);
    canvas.drawLine(Offset(-extent, 0), const Offset(-14, 0), paint);
    canvas.drawLine(const Offset(14, 0), Offset(extent, 0), paint);
    canvas.drawCircle(Offset.zero, 3, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) =>
      oldDelegate is _HorizonLevelPainter &&
      (oldDelegate.rollDeg != rollDeg || oldDelegate.pitchDeg != pitchDeg);
}
