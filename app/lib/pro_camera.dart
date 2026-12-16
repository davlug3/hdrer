import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'capture_plan.dart';
import 'diagnostic_log.dart';

Future<Directory> captureRoot() async =>
    Directory('${(await getApplicationDocumentsDirectory()).path}/captures')
        .create(recursive: true);

class CameraSettings {
  int iso = 100, ns = 8333333, count = 3, stops = 1, delay = 2;
  double? focus;
}

class ProCamera extends StatefulWidget {
  const ProCamera({super.key, required this.settings, required this.stack,
      required this.remaining});
  final CameraSettings settings;
  final bool stack;
  final int remaining;
  @override
  State<ProCamera> createState() => _ProCameraState();
}

class _ProCameraState extends State<ProCamera> with WidgetsBindingObserver {
  static const view = 'hdrer/pro-camera';
  MethodChannel? channel;
  SensorLimits? sensor;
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
    DiagnosticLog.event('camera', 'Opening rear RAW camera');
    final bridge = MethodChannel('$view/$id');
    channel = bridge;
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'failed') fail(call.arguments.toString());
    });
    try {
      final data = await bridge.invokeMapMethod<Object?, Object?>('start');
      if (closed || !mounted) return;
      final limits = SensorLimits.fromMap(data!);
      DiagnosticLog.event('camera', 'Sensor ISO ${limits.minIso}-${limits.maxIso}; exposure ${limits.minNs}-${limits.maxNs} ns; focus=${limits.focus}; max frames=${limits.maxFrames}');
      final capacity = math.min(widget.remaining, limits.maxFrames);
      if (capacity < (widget.stack ? 2 : 3)) {
        throw StateError('Not enough capacity for this sequence.');
      }
      s.iso = s.iso.clamp(limits.minIso, limits.maxIso).toInt();
      s.ns = s.ns.clamp(limits.minNs, limits.maxNs).toInt();
      if (s.count > capacity) s.count = widget.stack ? 2 : 3;
      if (!limits.focus) s.focus = null;
      setState(() {
        sensor = limits;
        status = 'RAW DNG  ·  ${data['camera']}';
      });
      await adjust();
    } catch (e) { fail(e); }
  }

  Map<String, Object?> get settings => {
    'iso': s.iso, 'ns': s.ns, 'focus': s.focus,
  };

  Future<void> adjust() async {
    if (closed || busy) return;
    try { await channel!.invokeMethod<void>('adjust', settings); }
    catch (e) { fail(e); }
  }

  void update(VoidCallback change) {
    setState(change);
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 120), adjust);
  }

  Future<void> shoot(List<int> times) async {
    if (busy || closed) return;
    debounce?.cancel();
    setState(() => busy = true);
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
      setState(() => status = 'Saving ${times.length} DNGs • Hold steady');
      final files = await channel!.invokeListMethod<String>('capture', {
        ...settings, 'times': times, 'directory': dir.path,
      }).timeout(Duration(seconds: 45 + times.fold<int>(0, (a,b) => a+b) ~/ 1000000000));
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
          if (!p.endsWith('.dng')) {
            reason = 'non-dng output';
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
      DiagnosticLog.event('camera', 'Saved $got DNG frames in ${clock.elapsedMilliseconds} ms (${files.map((p) => File(p).lengthSync()).fold<int>(0, (a, b) => a + b)} bytes)');
      DiagnosticLog.resources();
      if (mounted && !closed) {
        closeCamera();
        Navigator.pop(context, files);
      }
    } catch (e) { fail(e); }
  }

  Widget dial(String label, int value, int low, int high, ValueChanged<int> change) {
    final x = high == low ? 0.0 : math.log(value / low) / math.log(high / low);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label),
      Slider(value: x.clamp(0.0, 1.0).toDouble(), semanticFormatterCallback: (_) => label,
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
    try {
      times = limits.exposures(iso: s.iso, baseNs: s.ns, count: s.count,
          stops: s.stops, stack: widget.stack);
    } on ArgumentError { times = null; }
    final allowed = math.min(widget.remaining, limits.maxFrames);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(status, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 12),
      dial('ISO ${s.iso}', s.iso, limits.minIso, limits.maxIso, (v) => s.iso = v),
      dial('Base shutter  ${shutterLabel(s.ns)}', s.ns, limits.minNs, limits.maxNs, (v) => s.ns = v),
      if (limits.focus) ...[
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
          Slider(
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
      choices('Frames', [for (int i = widget.stack ? 2 : 3; i <= allowed && i <= 7;
        i += widget.stack ? 1 : 2) i], s.count, (v) => '$v', (v) => s.count = v),
      if (!widget.stack) choices('Spacing', [1,2,3], s.stops, (v) => '$v EV', (v) => s.stops = v),
      choices('Timer', [0,2,5], s.delay, (v) => v == 0 ? 'Off' : '$v s', (v) => s.delay = v),
      const SizedBox(height: 12),
      Text(
        times == null
            ? 'Outside sensor range. Adjust shutter, spacing or frame count.'
            : widget.stack
                ? 'Stack (${times.length}× ${shutterLabel(times.first)} at ISO ${s.iso})'
                : List.generate(times.length, (idx) {
                    final ev = (idx - times!.length ~/ 2) * s.stops;
                    return '${shutterLabel(times[idx])} (${ev == 0 ? '0 EV' : (ev > 0 ? '+$ev EV' : '$ev EV')})';
                  }).join('  ·  '),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(icon: const Icon(Icons.camera_alt),
        label: Text(busy ? 'Capturing…' : widget.stack ? 'Capture stack' : 'Capture bracket'),
        onPressed: busy || times == null ? null : () => shoot(times!)),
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
            child: Platform.isAndroid
              ? AndroidView(viewType: view, onPlatformViewCreated: connect)
              : UiKitView(viewType: view, onPlatformViewCreated: connect))),
          Expanded(flex: 3, child: sensor == null
              ? Center(child: Text(status)) : controls(sensor!)),
        ])));
  }
}
