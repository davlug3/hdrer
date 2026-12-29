import 'dart:async';
import 'widgets/preview_monitor.dart';
import 'widgets/global_status.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'widgets/resettable_slider.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'video_plan.dart';

Future<Directory> videoRoot() async =>
    Directory('${(await getApplicationDocumentsDirectory()).path}/videos').create(recursive: true);

/// A separate native camera session: no still capture surface or HDR processing.
class ProVideo extends StatefulWidget {
  const ProVideo({super.key});
  @override
  State<ProVideo> createState() => _ProVideoState();
}

class _ProVideoState extends State<ProVideo> with WidgetsBindingObserver {
  static const view = 'hdrer/pro-video';
  MethodChannel? channel;
  List<VideoProfile> profiles = [];
  VideoProfile? chosen, opened;
  String? codec;
  bool audio = false, stabilize = false;
  bool busy = false, recording = false, closed = false;
  bool complete = false;
  String status = 'Discovering recording configurations…';
  final clock = Stopwatch();
  Timer? timer;
  double? audioLevel;
  String? audioKind;
  int? storageBytes;
  int? minIso, maxIso, minNs, maxNs;
  int iso = 100, ns = 8333333;
  bool manual = false;
  bool get manualAvailable => minIso != null && maxIso != null && minNs != null && maxNs != null &&
      minIso! > 0 && maxIso! >= minIso! && minNs! > 0 && maxNs! >= minNs!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  bool get active => mounted && !closed;
  Future<void> connect(int id) async {
    final bridge = MethodChannel('$view/$id');
    channel = bridge;
    bridge.setMethodCallHandler((call) async {
      if (call.method == 'failed' && active) {
        setState(() { status = call.arguments.toString(); busy = false; recording = false; });
        await shutdown();
      }
    });
    try {
      final values = await GlobalActivity.track('Discovering video profiles', () => bridge.invokeListMethod<Object?>('profiles').timeout(const Duration(seconds: 15)));
      if (!active) return;
      final list = (values ?? []).map((v) =>
        VideoProfile.fromMap(Map<Object?, Object?>.from(v as Map))).toList();
      setState(() {
        profiles = list;
        chosen = list.isEmpty ? null : list.first;
        status = list.isEmpty ? 'No compatible native recording configuration.' : 'Select a recording configuration.';
      });
    } catch (e) { await fail(e); }
  }

  Future<void> open() async {
    final p = chosen;
    if (!active || p == null || busy) return;
    setState(() { busy = true; status = 'Opening selected camera…'; });
    final activity = GlobalActivity.begin('Opening video camera');
    try {
      final data = await channel!.invokeMapMethod<Object?, Object?>('open', {'id': p.id}).timeout(const Duration(seconds: 30));
      if (!active) return;
      final actual = VideoProfile.fromMap(data ?? {});
      if (!p.matchesOpened(actual) || actual.codecs.isEmpty) {
        throw StateError('Native recording profile differs from the selection.');
      }
      setState(() {
        opened = actual;
        minIso = (data?['minIso'] as num?)?.toInt();
        maxIso = (data?['maxIso'] as num?)?.toInt();
        minNs = (data?['minNs'] as num?)?.toInt();
        maxNs = (data?['maxNs'] as num?)?.toInt();
        if (manualAvailable) {
          iso = 100.clamp(minIso!,maxIso!).toInt();
          ns = (1000000000 ~/ (actual.fps * 2)).clamp(minNs!,maxNs!).toInt();
        }
        codec = actual.codecs.first;
        audio = false;
        stabilize = false;
        busy = false;
        status = 'Preview ready · SDR';
      });
    } catch (e) { await fail(e); } finally { activity.close(); }
  }

  Future<void> applyExposure() async {
    if (!active || busy || recording || !manualAvailable) return;
    setState(() => busy = true);
    final activity = GlobalActivity.begin('Applying video exposure');
    try {
      await channel!.invokeMethod<void>('adjust', {'iso': manual ? iso : null, 'ns': manual ? ns : null});
      if (active) setState(() => status = 'Preview exposure applied.');
    } catch (e) {
      if (active) setState(() => status = e.toString());
    } finally { activity.close(); if (active) setState(() => busy = false); }
  }

  Future<void> start() async {
    final p = opened;
    if (!active || p == null || codec == null || busy || recording) return;
    setState(() { busy = true; status = 'Preparing recorder…'; });
    final activity = GlobalActivity.begin('Preparing recording');
    try {
      p.validate(codec: codec!, useAudio: audio, stabilize: stabilize);
      if (manualAvailable) await channel!.invokeMethod<void>('adjust', {'iso': manual ? iso : null, 'ns': manual ? ns : null});
      final dir = await (await videoRoot()).createTemp('clip-');
      final output = '${dir.path}/${p.outputName()}';
      _expected = output;
      await channel!.invokeMethod<void>('start', {
        'path': output, 'codec': codec, 'audio': audio, 'stabilization': stabilize,
      }).timeout(const Duration(seconds: 40));
      if (!active) return;
      clock..reset()..start();
      setState(() { busy = false; recording = true; status = 'Recording'; });
      timer = Timer.periodic(const Duration(milliseconds: 500), (_) => poll());
    } catch (e) { await fail(e); } finally { activity.close(); }
  }

  String? _expected;
  bool polling = false;
  Future<void> poll() async {
    if (!active || !recording || polling) return;
    polling = true;
    try {
      final m = await channel!.invokeMapMethod<Object?, Object?>('metrics');
      if (active && recording) {
        setState(() {
        audioLevel = (m?['audioLevel'] as num?)?.toDouble();
        audioKind = m?['audioKind'] as String?;
        storageBytes = (m?['storageBytes'] as num?)?.toInt();
      });
      }
    } catch (_) { if (active && recording) setState(() {}); }
    finally { polling = false; }
  }

  Future<void> stop() async {
    if (!active || busy || !recording) return;
    setState(() { busy = true; status = 'Finalizing and verifying recording…'; });
    timer?.cancel();
    final activity = GlobalActivity.begin('Finalizing recording');
    try {
      final path = await channel!.invokeMethod<String>('stop').timeout(const Duration(seconds: 45));
      if (path == null || _expected == null) throw StateError('Recorder did not return a file.');
      final verified = await verifyClipPath(_expected!, path);
      if (!active) return;
      clock.stop();
      setState(() { recording = false; busy = false; complete = true;
        status = 'Saved original · ${(verified.lengthSync() / 1048576).toStringAsFixed(1)} MiB'; });
      await shutdown();
    } catch (e) { await fail(e); } finally { activity.close(); }
  }

  Future<void> fail(Object e) async {
    if (!active) return;
    timer?.cancel(); clock.stop();
    setState(() {
      busy = false; recording = false;
      status = 'Video stopped: ${e is PlatformException ? e.message ?? e.code : e}';
    });
    await shutdown();
  }

  Future<void> shutdown() async {
    if (closed) return;
    closed = true;
    timer?.cancel();
    try { await channel?.invokeMethod<void>('close').timeout(const Duration(seconds: 10)); } catch (_) {}
    channel?.setMethodCallHandler(null);
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused || state == AppLifecycleState.detached) && opened != null) {
      if (recording && !busy) { unawaited(stop()); }
      else { clock.stop(); setState(() { busy = false; recording = false; status = 'Camera paused. Any recoverable file stays in Saved videos.'; }); unawaited(shutdown()); }
    }
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    if (!closed) {
      closed = true;
      unawaited(channel?.invokeMethod<void>('close').catchError((Object _) {}) ?? Future<void>.value());
    }
    channel?.setMethodCallHandler(null);
    super.dispose();
  }

  String get elapsed {
    final t = clock.elapsed;
    return '${t.inMinutes.toString().padLeft(2,'0')}:${(t.inSeconds % 60).toString().padLeft(2,'0')}';
  }

  Widget controls() {
    final p = opened;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(status, style: Theme.of(context).textTheme.titleMedium),
      if (recording) Text(elapsed, style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 12),
      if (p == null && !closed) ...[
        DropdownButtonFormField<String>(
          initialValue: chosen?.id,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Camera · resolution · frame rate'),
          items: [for (final profile in profiles) DropdownMenuItem(
            value: profile.id, child: Text('${profile.label}${profile.codecs.isEmpty ? '' : ' · ${videoCodecLabel(profile.codecs.first)}'}', overflow: TextOverflow.ellipsis))],
          onChanged: busy || profiles.isEmpty ? null : (v) => setState(() => chosen = profiles.firstWhere((p) => p.id == v)),
        ),
        const SizedBox(height: 8),
        FilledButton(onPressed: chosen == null || busy ? null : open, child: const Text('Open recording profile')),
      ],
      if (p != null) ...[
        if (channel != null) PreviewMonitor(channel: channel!, enabled: !busy && !closed && !recording),
        Text('${p.width} × ${p.height} · ${p.fps} fps target · ${p.container.toUpperCase()}'),
        if (p.bitrate != null) Text('Encoder target: ${(p.bitrate! / 1000000).toStringAsFixed(1)} Mbps'),
        DropdownButtonFormField<String>(
          initialValue: codec,
          decoration: const InputDecoration(labelText: 'Codec'),
          items: [for (final c in p.codecs) DropdownMenuItem(value: c, child: Text(videoCodecLabel(c)))],
          onChanged: closed || busy || recording ? null : (v) => setState(() => codec = v),
        ),
        if (manualAvailable) ...[
          SwitchListTile(title: const Text('Manual video exposure'), value: manual,
            onChanged: closed || busy || recording ? null : (v) => setState(() => manual = v)),
          if (manual) ...[
            Text('ISO $iso'),
            ResettableSlider(defaultValue: 100, min: minIso!.toDouble(), max: maxIso!.toDouble(), value: iso.toDouble(),
              onChanged: closed || busy || recording || minIso == maxIso ? null : (v) => setState(() => iso = v.round())),
            Text('Shutter ${(ns/1000000).toStringAsFixed(2)} ms · ${(ns * p.fps * 360 / 1e9).toStringAsFixed(1)}°'),
            ResettableSlider(defaultValue: (1000000000 ~/ (p.fps * 2)).toDouble(), min: minNs!.toDouble(), max: maxNs!.toDouble(), value: ns.toDouble(),
              onChanged: closed || busy || recording || minNs == maxNs ? null : (v) => setState(() => ns = v.round())),
          ],
          OutlinedButton(onPressed: closed || busy || recording ? null : applyExposure, child: const Text('Apply exposure to viewfinder')),
        ],
        SwitchListTile(title: const Text('Record microphone audio'), value: audio,
          subtitle: const Text('Off produces a silent video; no audio track.'),
          onChanged: closed || busy || recording || !p.audio ? null : (v) => setState(() => audio = v)),
        SwitchListTile(title: const Text('Video stabilization'), value: stabilize,
          onChanged: closed || busy || recording || !p.stabilization ? null : (v) => setState(() => stabilize = v)),
        if (recording && audio && audioLevel != null) ...[
          Text(audioKind == 'db' ? 'Microphone average ${audioLevel!.toStringAsFixed(1)} dBFS' : 'Microphone peak'),
          LinearProgressIndicator(value: audioKind == 'db'
            ? ((audioLevel! + 60) / 60).clamp(0.0, 1.0).toDouble()
            : audioLevel!.clamp(0.0, 1.0).toDouble()),
        ],
        if (recording && storageBytes != null) Text('Free storage: ${(storageBytes! / (1024 * 1024 * 1024)).toStringAsFixed(2)} GiB'),
        FilledButton.icon(
          icon: Icon(recording ? Icons.stop : Icons.fiber_manual_record),
          label: Text(recording ? 'Stop recording' : 'Record'),
          onPressed: closed || busy ? null : recording ? stop : start),
      ],
      if (closed)
        OutlinedButton(onPressed: () => Navigator.pop(context, complete), child: const Text('Back to videos')),
      const Text('Original recording is saved locally. HDR, Log and unsupported settings are not simulated.'),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    return PopScope(
      canPop: !busy && !recording,
      child: Scaffold(appBar: AppBar(title: const Text('Pro video')),
        body: SafeArea(child: Flex(direction: landscape ? Axis.horizontal : Axis.vertical, children: [
          Expanded(flex: 3, child: ColoredBox(color: Colors.black, child: closed
            ? const Center(child: Icon(Icons.videocam_off, color: Colors.white70))
            : Platform.isAndroid ? AndroidView(viewType: view, onPlatformViewCreated: connect)
            : UiKitView(viewType: view, onPlatformViewCreated: connect))),
          Expanded(flex: 2, child: controls()),
        ]))),
    );
  }
}
