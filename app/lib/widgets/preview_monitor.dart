import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'resettable_slider.dart';
import 'package:flutter/services.dart';
import '../preview_signal.dart';

/// Optional preview-only monitoring. Requests are serialized and stop when closed.
class PreviewMonitor extends StatefulWidget {
  final MethodChannel channel;
  final bool enabled;
  const PreviewMonitor({super.key, required this.channel, required this.enabled});

  @override
  State<PreviewMonitor> createState() => _PreviewMonitorState();
}

class _PreviewMonitorState extends State<PreviewMonitor> {
  static const modes = {
    'off': 'Telemetry only',
    'hist': 'RGB / luminance histogram',
    'wave': 'Luminance waveform',
    'parade': 'RGB parade',
    'vector': 'Vectorscope',
    'false': 'False color map',
    'zebra': 'Zebra map',
    'focus': 'Edge / focus map',
  };
  String mode = 'hist';
  bool open = false, pending = false;
  Timer? timer;
  PreviewSignal? frame;
  Map<Object?, Object?> telemetry = {};
  String? error;
  double zebra = 235, focus = 40;

  void sync() {
    timer?.cancel();
    timer = null;
    if (open && widget.enabled) {
      timer = Timer.periodic(const Duration(milliseconds: 500), (_) => poll());
      unawaited(poll());
    } else {
      frame = null;
    }
  }

  @override
  void didUpdateWidget(covariant PreviewMonitor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled || oldWidget.channel != widget.channel) {
      frame = null;
      telemetry = {};
      sync();
    }
  }

  Future<void> poll() async {
    if (!mounted || !open || !widget.enabled || pending) return;
    pending = true;
    final channel = widget.channel;
    final sample = mode != 'off' && telemetry['scopeAvailable'] != false;
    try {
      final data = await channel.invokeMapMethod<Object?, Object?>('monitor', {'sample': sample});
      if (!mounted || !open || !widget.enabled || channel != widget.channel) return;
      if (data == null) throw const FormatException('No monitoring response.');
      final next = data['rgb'] == null ? null : PreviewSignal.fromMap(data);
      setState(() { telemetry = data; frame = next; error = null; });
    } catch (e) {
      if (mounted && open && widget.enabled && channel == widget.channel) {
        setState(() { frame = null; error = 'Monitoring unavailable: $e'; });
      }
    } finally {
      pending = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = frame;
    final battery = telemetry['batteryPercent'];
    final bytes = telemetry['storageBytes'];
    final thermal = telemetry['thermal'];
    return ExpansionTile(
      title: const Text('Preview monitoring'),
      onExpansionChanged: (v) { setState(() => open = v); sync(); },
      children: [
        if (!widget.enabled) const Text('Monitoring paused during capture or recording.'),
        if (widget.enabled) ...[
          if (battery is num || bytes is num || thermal is String)
            Text([
              if (battery is num) 'Battery $battery%',
              if (bytes is num) 'Free ${(bytes / (1024*1024*1024)).toStringAsFixed(1)} GiB',
              if (thermal is String) 'Thermal: $thermal',
            ].join(' · ')),
          if (error != null) Text(error!),
          if (telemetry['scopeAvailable'] == false)
            Text(telemetry['reason']?.toString() ?? 'Pixel scopes unavailable.')
          else ...[
            DropdownButton<String>(
              isExpanded: true, value: mode,
              items: [for (final entry in modes.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value))],
              onChanged: (v) {
                if (v == null) return;
                setState(() { mode = v; frame = null; });
                unawaited(poll());
              },
            ),
            if (mode != 'off') ...[
              if (mode == 'zebra') ...[
                Text('Zebra threshold: ${zebra.round()} / 255 luma'),
                ResettableSlider(defaultValue: 235, value: zebra, min: 0, max: 255, onChanged: (v) => setState(() => zebra = v)),
              ],
              if (mode == 'focus') ...[
                Text('Edge threshold: ${focus.round()}'),
                ResettableSlider(defaultValue: 40, value: focus, min: 1, max: 255, onChanged: (v) => setState(() => focus = v)),
              ],
              if (data != null) ...[
                SizedBox(height: 150, width: double.infinity,
                  child: CustomPaint(painter: _ScopePainter(data, mode, zebra.round(), focus.round()))),
                Text('Mean luma ${data.meanPercent.toStringAsFixed(1)}% · Near-white channel ${data.highlightPercent.toStringAsFixed(1)}% · Near-black RGB ${data.shadowPercent.toStringAsFixed(1)}%'),
              ] else Text(telemetry['reason']?.toString() ?? 'Waiting for preview sample…'),
              const Text('Sampled 8-bit SDR preview RGB · estimated Rec.709 luma. Not RAW, HDR or calibrated sensor clipping. Maps are separate from the viewfinder and never saved to media.'),
            ],
          ],
        ],
      ],
    );
  }
}

/// Compact live histogram inset for the viewfinder (reference-style).
/// Polls the same native preview sample as [PreviewMonitor]; hides
/// itself when monitoring is disabled or unavailable (e.g. iOS).
class PreviewHistogramInset extends StatefulWidget {
  final MethodChannel channel;
  final bool enabled;
  final VoidCallback? onTap;
  const PreviewHistogramInset({
    super.key,
    required this.channel,
    required this.enabled,
    this.onTap,
  });

  @override
  State<PreviewHistogramInset> createState() => _PreviewHistogramInsetState();
}

class _PreviewHistogramInsetState extends State<PreviewHistogramInset> {
  Timer? timer;
  bool pending = false;
  PreviewSignal? frame;

  void _sync() {
    timer?.cancel();
    timer = null;
    if (widget.enabled) {
      timer = Timer.periodic(const Duration(milliseconds: 600), (_) => poll());
      unawaited(poll());
    } else if (frame != null && mounted) {
      setState(() => frame = null);
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant PreviewHistogramInset oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled || oldWidget.channel != widget.channel) {
      frame = null;
      _sync();
    }
  }

  Future<void> poll() async {
    if (!mounted || !widget.enabled || pending) return;
    pending = true;
    final channel = widget.channel;
    try {
      final data = await channel.invokeMapMethod<Object?, Object?>(
          'monitor', {'sample': true});
      if (!mounted || !widget.enabled || channel != widget.channel) return;
      PreviewSignal? next;
      if (data != null && data['rgb'] != null && data['scopeAvailable'] != false) {
        next = PreviewSignal.fromMap(data);
      }
      if (next != frame) setState(() => frame = next);
    } catch (_) {
      if (mounted && frame != null) setState(() => frame = null);
    } finally {
      pending = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = frame;
    if (data == null) return const SizedBox.shrink();
    return Tooltip(
      message: 'Histogram (tap for scopes)',
      child: GestureDetector(
        onTap: widget.onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SizedBox(
            width: 104,
            height: 60,
            child: CustomPaint(painter: _ScopePainter(data, 'hist', 235, 40)),
          ),
        ),
      ),
    );
  }
}

class _ScopePainter extends CustomPainter {
  final PreviewSignal frame;
  final String mode;
  final int zebra, focus;
  _ScopePainter(this.frame, this.mode, this.zebra, this.focus);
  static const colors = [Colors.redAccent, Colors.greenAccent, Colors.blueAccent, Colors.white70];

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint();
    canvas.drawRect(Offset.zero & size, p..color = Colors.black);
    if (mode == 'false' || mode == 'zebra' || mode == 'focus') {
      final scale = math.min(size.width/frame.width, size.height/frame.height);
      final ox = (size.width-frame.width*scale)/2, oy = (size.height-frame.height*scale)/2;
      for (var i=0;i<frame.luma.length;i++) {
        final x=i%frame.width, y=i~/frame.width, l=frame.luma[i];
        var c = Color.fromARGB(255,frame.rgb[i*3],frame.rgb[i*3+1],frame.rgb[i*3+2]);
        if (mode == 'false') {
          c = l < 16 ? Colors.purple : l < 64 ? Colors.blue : l < 116 ? Colors.cyan :
              l < 160 ? Colors.green : l < 208 ? Colors.yellow : l < 245 ? Colors.orange : Colors.red;
        } else if (mode == 'zebra' && frame.zebra(i,zebra) && (x+y)%6<3) {
          c = Colors.yellow;
        } else if (mode == 'focus' && frame.edge[i]>=focus) {
          c = Colors.greenAccent;
        }
        canvas.drawRect(Rect.fromLTWH(ox+x*scale,oy+y*scale,scale+.25,scale+.25),p..color=c);
      }
      return;
    }
    for (var i=1;i<4;i++) {
      canvas.drawLine(Offset(0,size.height*i/4),Offset(size.width,size.height*i/4),p..color=Colors.white24);
    }
    if (mode == 'hist') {
      var peak = 1;
      for (final h in frame.histogram) {
        for(final n in h) { peak=math.max(peak,n); }
      }
      for (var c=0;c<4;c++) {
        final path=Path();
        for (var i=0;i<64;i++) {
          final x=i*size.width/63, y=size.height*(1-frame.histogram[c][i]/peak);
          if (i==0) { path.moveTo(x,y); } else { path.lineTo(x,y); }
        }
        canvas.drawPath(path,p..color=colors[c]..style=PaintingStyle.stroke..strokeWidth=1.5);
      }
      return;
    }
    void density(List<int> values, double left, double width, Color color) {
      var peak=1;
      for(final n in values) { peak=math.max(peak,n); }
      for(var i=0;i<values.length;i++) {
        if(values[i]==0) continue;
        final alpha=(60+195*math.sqrt(values[i]/peak)).round();
        canvas.drawRect(Rect.fromLTWH(left+(i%64)*width/64,(63-i~/64)*size.height/64,
          width/64+.2,size.height/64+.2),p..color=color.withAlpha(alpha));
      }
    }
    if(mode=='wave') {
      density(frame.waveform[3],0,size.width,Colors.white);
    } else if(mode=='parade') {
      for(var c=0;c<3;c++) {
        density(frame.waveform[c],c*size.width/3,size.width/3,colors[c]);
      }
    } else if(mode=='vector') {
      final side=math.min(size.width,size.height);
      final left=(size.width-side)/2;
      density(frame.vectorscope,left,side,Colors.cyanAccent);
      canvas.drawLine(Offset(size.width/2,0),Offset(size.width/2,size.height),p..color=Colors.white38);
    }
  }

  @override
  bool shouldRepaint(covariant _ScopePainter old) =>
    old.frame != frame || old.mode != mode || old.zebra != zebra || old.focus != focus;
}
