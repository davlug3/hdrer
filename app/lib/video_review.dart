import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'widgets/resettable_slider.dart';
import 'package:flutter/services.dart';

class VideoReview extends StatefulWidget {
  const VideoReview({super.key, required this.path, required this.title});
  final String path, title;
  @override
  State<VideoReview> createState() => _VideoReviewState();
}
class _VideoReviewState extends State<VideoReview> with WidgetsBindingObserver {
  static const view = 'hdrer/video-review';
  MethodChannel? channel;
  Timer? timer;
  int position = 0, duration = 0;
  bool playing = false, seeking = false, polling = false;
  String? error;

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) unawaited(command("pause"));
  }
  Future<void> connect(int id) async {
    channel = MethodChannel('$view/$id');
    try {
      await channel!.invokeMethod<void>('open', {'path': widget.path}).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      timer = Timer.periodic(const Duration(milliseconds: 500), (_) => poll());
      await poll();
    } catch (e) { if (mounted) setState(() => error = e.toString()); }
  }
  Future<void> poll() async {
    if (polling || seeking || !mounted) return;
    polling = true;
    try {
      final data = await channel?.invokeMapMethod<Object?,Object?>('state');
      if (mounted && data != null) {
        setState(() {
        duration = (data['duration'] as num).toInt().clamp(0, 1 << 40).toInt();
        position = (data['position'] as num).toInt().clamp(0,duration).toInt();
        playing = data['playing'] == true;
      });
      }
    } catch (e) { if (mounted) { setState(() => error = e.toString()); timer?.cancel(); } }
    finally { polling = false; }
  }
  Future<void> command(String method, [Map<String,Object>? args]) async {
    try { await channel?.invokeMethod<void>(method,args); await poll(); }
    catch (e) { if (mounted) setState(() => error = e.toString()); }
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    unawaited(channel?.invokeMethod<void>('close').catchError((Object _) {}) ?? Future<void>.value());
    super.dispose();
  }
  String stamp(int ms) => '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2,'0')}';
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(child: Column(children: [
      Expanded(child: ColoredBox(color: Colors.black, child: error != null
        ? Center(child: Padding(padding: const EdgeInsets.all(16), child: Text(error!)))
        : Platform.isAndroid ? AndroidView(viewType: view, onPlatformViewCreated: connect)
        : UiKitView(viewType: view,onPlatformViewCreated: connect))),
      Padding(padding: const EdgeInsets.all(12), child: Row(children: [
        IconButton(icon: Icon(playing ? Icons.pause : Icons.play_arrow), tooltip: playing ? 'Pause' : 'Play',
          onPressed: duration <= 0 || error != null ? null : () => command(playing ? 'pause' : 'play')),
        Text(stamp(position)),
        Expanded(child: ResettableSlider(defaultValue: 0,min: 0, max: duration > 0 ? duration.toDouble() : 1,
          value: position.toDouble(),
          onChanged: duration <= 0 ? null : (v) => setState(() { seeking = true; position = v.round(); }),
          onChangeEnd: (v) async { await command('seek', {'position': v.round()}); if (mounted) setState(() => seeking = false); })),
        Text(stamp(duration)),
      ])),
    ])),
  );
}
