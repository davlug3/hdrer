import 'dart:async';
import 'widgets/preview_monitor.dart';
import 'widgets/global_status.dart';
import 'dart:io';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'widgets/resettable_slider.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'capture_plan.dart';
import 'diagnostic_log.dart';

Future<Directory> captureRoot() async =>
    Directory('${(await getApplicationDocumentsDirectory()).path}/captures')
        .create(recursive: true);

class CameraSettings {
  int iso = 100, ns = 8333333, count = 3, stops = 1, delay = 2;
  double? focus;
  String? cameraId;
  String format = 'dng';
  int quality = 100;
  int awbMode = 1;
  bool awbLock = false, torch = false, autoExposure = false;
  int evIndex = 0;
  double? aperture, kelvin;
  double tint = 0;
  double zoom = 1;
  bool ois = false;
  bool professional = true, grid = false;
}

class ProCamera extends StatefulWidget {
  const ProCamera({super.key, required this.settings, required this.stack,
      required this.remaining, this.requiredFormat});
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
  SensorLimits? sensor;
  Map<Object?, Object?> capabilities = {};
  String mode = 'default';
  String custom = '-2, 0, 1.5';
  String isoCustom = '100, 200, 400';
  String focusCustom = '0.1, 0.5, 0.9';
  double get maxZoom => (capabilities['maxZoom'] as num?)?.toDouble() ?? 1;
  List<int> get awbModes => (capabilities['awbModes'] as List? ?? const []).whereType<num>().map((v) => v.toInt()).toList();
  List<double> get apertures => (capabilities['apertures'] as List? ?? const []).whereType<num>().map((v) => v.toDouble()).toList();
  int get evMin => (capabilities['evMin'] as num?)?.toInt() ?? 0;
  int get evMax => (capabilities['evMax'] as num?)?.toInt() ?? 0;
  double get evStep => (capabilities['evStep'] as num?)?.toDouble() ?? 0;
  bool supports(String key) => capabilities[key] == true;
  CameraSettings get s => widget.settings;
  bool busy = false, closed = false;
  String? error;
  String status = 'Opening rear camera…';
  Timer? debounce;
  final FocusNode _focusNode = FocusNode();
  bool _focusOptionsOpen = false;

  @override
  void initState() {
    super.initState();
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
    closed = true;
    DiagnosticLog.event('camera', 'Closed');
    debounce?.cancel();
    channel?.setMethodCallHandler(null);
    unawaited(channel?.invokeMethod<void>('close').catchError((Object _) {}));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      closeCamera();
      if (mounted) setState(() => error = 'Camera paused. Go back and reopen it.');
    }
  }

  @override
  void dispose() {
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

  Future<void> connect(int id) async {
    if (closed) return;
    DiagnosticLog.event('camera', 'Opening camera');
    final bridge = MethodChannel('$view/$id');
    channel = bridge;
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'failed') fail(call.arguments.toString());
    });
    try {
      final format = widget.requiredFormat ?? await showDialog<String>(
        context: context, builder: (context) => SimpleDialog(title: const Text('Capture format'),
          children: [
            SimpleDialogOption(onPressed: () => Navigator.pop(context, 'dng'), child: const Text('Bayer RAW (DNG)')),
            SimpleDialogOption(onPressed: () => Navigator.pop(context, 'jpg'), child: const Text('JPEG')),
          ]));
      if (!mounted || closed) return;
      if (format == null) { Navigator.pop(context); return; }
      s.format = format;
      final cameras = await GlobalActivity.track('Discovering cameras', () => bridge.invokeListMethod<Object?>('cameras', {'format': format})) ?? [];
      if (!mounted || closed) return;
      final options = cameras.whereType<Map>().toList();
      if (options.isEmpty) throw StateError('No rear camera reports the requested manual capture capability.');
      String? selected;
      if (options.length == 1) {
        selected = options.first['id'] as String;
      } else {
        selected = await showDialog<String>(context: context, builder: (context) => SimpleDialog(
          title: const Text('Select camera'),
          children: [
            for (final camera in options)
              SimpleDialogOption(onPressed: () => Navigator.pop(context, camera['id']),
                child: Text(camera['label'].toString())),
          ],
        ));
      }
      if (!mounted || closed) return;
      if (selected == null) { Navigator.pop(context); return; }
      s.cameraId = selected;
      final data = await GlobalActivity.track('Opening camera', () => bridge.invokeMapMethod<Object?, Object?>('start', {'cameraId': selected}));
      if (closed || !mounted) return;
      if (data == null) throw StateError('Camera did not report capabilities.');
      final limits = SensorLimits.fromMap(data);
      capabilities = data;
      await restoreSettings();
      if (!mounted || closed) return;
      s.torch = false; // Never energize a torch from persisted settings.
      s.zoom = 1; // Never start with a cropped capture.
      if (!supports('ois')) s.ois = false;
      DiagnosticLog.event('camera', 'Sensor ISO ${limits.minIso}-${limits.maxIso}; exposure ${limits.minNs}-${limits.maxNs} ns; focus=${limits.focus}; max frames=${limits.maxFrames}');
      final capacity = math.min(widget.remaining, limits.maxFrames);
      if (capacity < 1) throw StateError('No remaining capture capacity.');
      if (capacity < (widget.stack ? 2 : 3)) mode = 'single';
      if (awbModes.isNotEmpty && !awbModes.contains(s.awbMode)) s.awbMode = awbModes.contains(1) ? 1 : awbModes.first;
      if (!supports('awbLock')) s.awbLock = false;
      if (!supports('torch')) s.torch = false;
      if (!supports('kelvin')) s.kelvin = null;
      if (!apertures.contains(s.aperture)) s.aperture = null;
      s.autoExposure = false;
      s.evIndex = 0;
      s.iso = s.iso.clamp(limits.minIso, limits.maxIso).toInt();
      s.ns = s.ns.clamp(limits.minNs, limits.maxNs).toInt();
      if (s.count > capacity || s.count < (widget.stack ? 2 : 3)) s.count = widget.stack ? 2 : 3;
      if (!limits.focus) s.focus = null;
      setState(() {
        sensor = limits;
        status = '${s.format.toUpperCase()}  ·  ${data['camera']}';
      });
      await adjust();
    } catch (e) { fail(e); }
  }

  Map<String, Object?> get settings => {
    'iso': s.iso, 'ns': s.ns, 'focus': s.focus,
    'autoExposure': mode == 'single' && s.autoExposure,
    'evIndex': mode == 'single' && s.autoExposure ? s.evIndex : 0,
    'awbMode': s.awbMode, 'awbLock': s.awbLock, 'aperture': s.aperture,
    'torch': s.torch, 'zoom': s.zoom, 'ois': s.ois, 'kelvin': s.kelvin, 'tint': s.tint, 'quality': s.quality,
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
      if (s.focus != null && (!s.focus!.isFinite || s.focus! < 0 || s.focus! > 1)) s.focus = null;
      if (s.kelvin != null && (!s.kelvin!.isFinite || s.kelvin! < 2500 || s.kelvin! > 10000)) s.kelvin = null;
    } catch (_) { /* Corrupt preference fields must not prevent camera access. */ }
  }

  Future<void> adjust() async {
    if (closed || busy) return;
    try {
      final requested = {...settings, 'grid': s.grid};
      await channel!.invokeMethod<void>('adjust', requested);
      if (closed) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(preferenceKey, jsonEncode(requested));
    }
    catch (e) { if (mounted && !closed) setState(() => status = e.toString()); }
  }

  void update(VoidCallback change) {
    setState(change);
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 120), adjust);
  }

  Future<void> shoot(List<int> times, List<int> isos, List<double>? focuses) async {
    if (busy || closed) return;
    debounce?.cancel();
    setState(() => busy = true);
    final activity = GlobalActivity.begin('Capturing photos');
    final clock = Stopwatch()..start();
    DiagnosticLog.event('camera', 'Capture ${widget.stack ? "stack" : "bracket"}: ISO ${s.iso}, times(ns)=$times, focus=${s.focus}');
    try {
      await channel!.invokeMethod<void>('adjust', settings);
      for (int t = s.delay; t > 0; t--) {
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
        ...settings, 'times': times, 'isos': isos, 'directory': dir.path,
        if (focuses != null) 'focusPositions': focuses,
      }).timeout(Duration(seconds: 45 + times.fold<int>(0, (a,b) => a+b) ~/ 1000000000 + (focuses == null ? 0 : 5 * focuses.length)));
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
      await File('${dir.path}/complete').writeAsString('${files!.length}',flush:true);
      DiagnosticLog.event('camera', 'Saved $got ${s.format} frames in ${clock.elapsedMilliseconds} ms (${files.map((p) => File(p).lengthSync()).fold<int>(0, (a, b) => a + b)} bytes)');
      DiagnosticLog.resources();
      if (mounted && !closed) {
        closeCamera();
        activity.close();
        if (focuses != null) {
          await showDialog<void>(context: context, builder: (context) => AlertDialog(
            title: const Text('Focus bracket saved'),
            content: const Text('Originals and lens metadata are in Saved captures. Focus stacking is not implemented yet; these photos will not be automatically imported into the HDR project.'),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
          ));
          if (mounted) Navigator.pop(context);
        } else {
          Navigator.pop(context, files);
        }
      }
    } catch (e) { fail(e); } finally { activity.close(); }
  }

  Widget dial(String label, int value, int low, int high, int reset, ValueChanged<int> change) {
    final x = high == low ? 0.0 : math.log(value / low) / math.log(high / low);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label),
      ResettableSlider(value: x.clamp(0.0, 1.0).toDouble(),
        defaultValue: high == low ? 0 : math.log(reset.clamp(low, high) / low) / math.log(high / low), semanticFormatterCallback: (_) => label,
        onChanged: busy || high == low ? null : (v) => update(() {
          change((low * math.pow(high / low, v)).round().clamp(low, high).toInt());
        })),
    ]);
  }

  Widget choices(String label, List<int> items, int current,
      String Function(int) title, ValueChanged<int> change) =>
    Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text(label),
      for (final i in items)
        ChoiceChip(label: Text(title(i)), selected: current == i,
          onSelected: busy ? null : (_) => setState(() => change(i))),
    ]);

  Widget controls(SensorLimits limits) {
    List<int>? times;
    List<int>? isos;
    List<double>? focuses;
    final allowed = math.min(widget.remaining, limits.maxFrames);
    try {
      if (mode == 'single') {
        times = [s.ns];
      } else if (mode == 'custom') {
        times = limits.customExposures(s.iso, s.ns, custom.split(',').map((v) => double.parse(v.trim())).toList());
      } else if (mode == 'focus') {
        focuses = limits.focusSequence(focusCustom.split(',').map((v) => double.parse(v.trim())).toList());
        times = List.filled(focuses.length, s.ns);
      } else if (mode == 'iso') {
        isos = isoCustom.split(',').map((v) => int.parse(v.trim())).toList();
        times = limits.isoSequence(isos, s.ns);
      } else {
        times = limits.exposures(iso: s.iso, baseNs: s.ns, count: s.count,
            stops: s.stops, stack: mode == 'burst' || widget.stack);
      }
      if (times.length > allowed || times.any((v) => v < limits.minNs || v > limits.maxNs)) throw ArgumentError('Sequence exceeds remaining capacity.');
      isos ??= List.filled(times.length, s.iso);
    } on ArgumentError { times = null; } on FormatException { times = null; }
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(status, style: Theme.of(context).textTheme.titleMedium),
      if (channel != null) PreviewMonitor(channel: channel!, enabled: !busy && !closed),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        initialValue: mode,
        decoration: const InputDecoration(labelText: 'Capture mode'),
        items: [
          if (allowed >= (widget.stack ? 2 : 3)) const DropdownMenuItem(value: 'default', child: Text('Project bracket / stack')),
          const DropdownMenuItem(value: 'single', child: Text('Single photo')),
          if (allowed >= 2 && supports('focusBracket')) const DropdownMenuItem(value: 'focus', child: Text('Focus bracket (save originals)')),
          if (allowed >= 2) ...const [
            DropdownMenuItem(value: 'burst', child: Text('Manual burst')),
            DropdownMenuItem(value: 'custom', child: Text('Custom EV bracket')),
            DropdownMenuItem(value: 'iso', child: Text('ISO bracket')),
          ],
        ],
        onChanged: busy ? null : (v) => update(() { mode = v!; if (mode != 'single') s.autoExposure = false;
          if (mode == 'burst' && (s.count < 2 || s.count > allowed)) s.count = 2;
          if (mode == 'default' && !widget.stack && (s.count.isEven || s.count < 3 || s.count > allowed)) s.count = 3;
        }),
      ),
      if (mode == 'single' && supports('autoExposure'))
        SwitchListTile(title: const Text('Automatic exposure'), value: s.autoExposure,
          onChanged: busy ? null : (v) => update(() => s.autoExposure = v)),
      if (mode == 'single' && s.autoExposure) ...[
        if (evMax > evMin && evStep > 0)
          ResettableSlider(defaultValue: 0, value: s.evIndex.toDouble(), min: evMin.toDouble(), max: evMax.toDouble(),
            divisions: evMax - evMin, label: '${(s.evIndex * evStep).toStringAsFixed(1)} EV',
            onChanged: busy ? null : (v) => update(() => s.evIndex = v.round())),
        Text('Exposure compensation ${(s.evIndex * evStep).toStringAsFixed(1)} EV'),
      ] else ...[
        dial('ISO ${s.iso}', s.iso, limits.minIso, limits.maxIso, 100, (v) => s.iso = v),
        dial('Base shutter  ${shutterLabel(s.ns)}', s.ns, limits.minNs, limits.maxNs, 8333333, (v) => s.ns = v),
      ],
      SwitchListTile(title: const Text('Professional controls'), value: s.professional,
        onChanged: busy ? null : (v) => setState(() => s.professional = v)),
      if (s.professional) ...[
        if (maxZoom > 1) ...[
          Text('JPEG digital zoom ${s.zoom.toStringAsFixed(2)}× · crops sensor view'),
          const Text('For panorama angles, keep the same zoom and lens.'),
          ResettableSlider(defaultValue: 1, min: 1, max: maxZoom, value: s.zoom, onChanged: busy ? null : (v) => update(() => s.zoom = v)),
        ] else if (s.format == 'dng') const Text('RAW uses the full sensor; digital zoom is disabled.'),
        if (supports('ois')) SwitchListTile(title: const Text('Optical image stabilization'), value: s.ois,
          subtitle: const Text('Hardware request; capture fails if the camera cannot confirm OIS.'),
          onChanged: busy ? null : (v) => update(() => s.ois = v)),
        SwitchListTile(title: const Text('Composition grid'), value: s.grid,
          onChanged: busy ? null : (v) => update(() => s.grid = v)),
        if (awbModes.length > 1)
          DropdownButtonFormField<int>(initialValue: s.awbMode,
            decoration: const InputDecoration(labelText: 'White balance'),
            items: [for (final wb in awbModes) DropdownMenuItem(value: wb,
              child: Text(const {1:'Auto',2:'Incandescent',3:'Fluorescent',4:'Warm fluorescent',5:'Daylight',6:'Cloudy',7:'Twilight',8:'Shade'}[wb] ?? 'Mode $wb'))],
            onChanged: busy ? null : (v) => update(() => s.awbMode = v!)),
        if (supports('kelvin')) ...[
          SwitchListTile(title: const Text('Manual white balance'), value: s.kelvin != null,
            onChanged: busy ? null : (v) => update(() => s.kelvin = v ? 5500 : null)),
          if (s.kelvin != null) ...[
            Text('${s.kelvin!.round()} K'),
            ResettableSlider(defaultValue: 5500, min: 2500, max: 10000, value: s.kelvin!, onChanged: busy ? null : (v) => update(() => s.kelvin = v)),
            Text('Tint ${s.tint.round()}'),
            ResettableSlider(defaultValue: 0, min: -100, max: 100, value: s.tint, onChanged: busy ? null : (v) => update(() => s.tint = v)),
          ],
        ],
        if (supports('awbLock') && s.kelvin == null)
          SwitchListTile(title: const Text('White balance lock'), value: s.awbLock,
            onChanged: busy ? null : (v) => update(() => s.awbLock = v)),
        if (apertures.length > 1)
          DropdownButtonFormField<double>(initialValue: s.aperture,
            decoration: const InputDecoration(labelText: 'Aperture'),
            items: [for (final f in apertures) DropdownMenuItem(value: f, child: Text('f/${f.toStringAsFixed(1)}'))],
            onChanged: busy ? null : (v) => update(() => s.aperture = v)),
        if (supports('torch'))
          SwitchListTile(title: const Text('Continuous torch'), value: s.torch,
            onChanged: busy ? null : (v) => update(() => s.torch = v)),
        if (Platform.isAndroid && s.format == 'jpg') ...[
          Text('JPEG quality ${s.quality}%'),
          ResettableSlider(defaultValue: 100, min: 1, max: 100, divisions: 99, value: s.quality.toDouble(),
            onChanged: busy ? null : (v) => update(() => s.quality = v.round())),
        ],
        const Text('Only controls reported by this camera are shown.'),
      ],
      if (mode == 'custom')
        TextFormField(initialValue: custom, enabled: !busy, decoration: const InputDecoration(labelText: 'EV offsets, comma separated'),
          onChanged: (v) => setState(() => custom = v)),
      if (mode == 'iso')
        TextFormField(initialValue: isoCustom, enabled: !busy, decoration: const InputDecoration(labelText: 'ISO values, comma separated'),
          onChanged: (v) => setState(() => isoCustom = v)),
      if (!supports('focusBracket') && limits.focus && s.professional)
        const Text('Focus brackets unavailable: verified lens-settling capture is not supported on this platform/camera.'),
      if (mode == 'focus') ...[
        TextFormField(initialValue: focusCustom, enabled: !busy,
          decoration: const InputDecoration(labelText: 'Focus positions (0 near, 1 far)'),
          onChanged: (v) => setState(() => focusCustom = v)),
        const Text('Fixed exposure and white balance. Only save the bracket; do not merge it as HDR.'),
      ] else if (limits.focus) ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Manual focus'),
          value: s.focus != null,
          onChanged: busy ? null : (v) {
            update(() {
              s.focus = v ? 0.5 : null;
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
              const Text('Focus position (Near -> Far)'),
              Text('${(s.focus! * 100).round()}%'),
            ],
          ),
          ResettableSlider(
            defaultValue: .5,
            focusNode: _focusNode,
            value: s.focus!,
            label: 'Near to far',
            onChanged: busy ? null : (v) => update(() => s.focus = v),
          ),
          if (_focusOptionsOpen)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(label: const Text('Near'), onPressed: busy ? null : () => update(() => s.focus = 0.0)),
                ActionChip(label: const Text('Mid (50%)'), onPressed: busy ? null : () => update(() => s.focus = 0.5)),
                ActionChip(label: const Text('Far'), onPressed: busy ? null : () => update(() => s.focus = 1.0)),
              ],
            ),
        ],
      ],
      if (mode == 'default' || mode == 'burst')
        choices('Frames', [for (int i = widget.stack || mode == 'burst' ? 2 : 3; i <= allowed && i <= 7;
        i += widget.stack || mode == 'burst' ? 1 : 2) i], s.count, (v) => '$v', (v) => s.count = v),
      if (mode == 'default' && !widget.stack) choices('Spacing', [1,2,3], s.stops, (v) => '$v EV', (v) => s.stops = v),
      choices('Timer', [0,2,5], s.delay, (v) => v == 0 ? 'Off' : '$v s', (v) => s.delay = v),
      const SizedBox(height: 12),
      Text(
        times == null
            ? 'Invalid sequence. Check exposure, spacing, lens positions or frame count.'
            : mode == 'single' && s.autoExposure
                ? 'Automatic single exposure'
                : List.generate(times.length, (idx) =>
                    '${shutterLabel(times![idx])} · ISO ${isos![idx]}' + (focuses == null ? '' : ' · Focus ${(focuses[idx]*100).round()}%')).join('  |  '),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(icon: const Icon(Icons.camera_alt),
        label: Text(busy ? 'Capturing…' : 'Capture ${times?.length ?? 0} ${s.format.toUpperCase()}'),
        onPressed: busy || times == null || isos == null ? null : () => shoot(times!, isos!, focuses)),
      OutlinedButton(onPressed: busy ? null : () => update(() {
        s.iso = 100.clamp(limits.minIso, limits.maxIso).toInt();
        s.ns = 8333333.clamp(limits.minNs, limits.maxNs).toInt();
        s.focus = null; s.autoExposure = false; s.evIndex = 0;
        s.awbMode = awbModes.contains(1) || awbModes.isEmpty ? 1 : awbModes.first;
        s.awbLock = false; s.kelvin = null; s.tint = 0; s.aperture = null;
        s.torch = false; s.grid = false; s.quality = 100; s.zoom = 1; s.ois = false;
      }), child: const Text('Reset camera controls')),
      const Text('Originals stay in Saved captures. Go back to cancel.'),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    return Scaffold(appBar: AppBar(title: const Text('Pro Camera')),
      body: SafeArea(child: error != null
        ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!)))
        : Flex(direction: landscape ? Axis.horizontal : Axis.vertical, children: [
          Expanded(flex: landscape ? 3 : 2, child: ColoredBox(color: Colors.black,
            child: Stack(fit: StackFit.expand, children: [
              Platform.isAndroid
                ? AndroidView(viewType: view, onPlatformViewCreated: connect)
                : UiKitView(viewType: view, onPlatformViewCreated: connect),
              if (s.grid) const IgnorePointer(child: CustomPaint(painter: _CompositionGrid())),
            ]))),
          Expanded(flex: 3, child: sensor == null
              ? Center(child: Text(status)) : controls(sensor!)),
        ])));
  }
}

class _CompositionGrid extends CustomPainter {
  const _CompositionGrid();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x99FFFFFF)..strokeWidth = 1;
    for (final f in [1 / 3, 2 / 3]) {
      canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), paint);
      canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), paint);
    }
  }
  @override
  bool shouldRepaint(_CompositionGrid oldDelegate) => false;
}
