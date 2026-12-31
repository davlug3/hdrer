import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared, non-blocking activity indicator. Multiple simultaneous tasks retain
/// independent leases so ending one never hides another.
class GlobalActivity {
  static final active = ValueNotifier<List<ActivityLease>>([]);
  static final _leases = <ActivityLease>[];
  static bool _publishPending = false;
  static void _publish() {
    if (_publishPending) return;
    _publishPending = true;
    scheduleMicrotask(() {
      _publishPending = false;
      active.value = List.unmodifiable(_leases);
    });
  }
  static ActivityLease begin(String label) {
    final lease = ActivityLease._(label);
    _leases.add(lease);
    _publish();
    return lease;
  }

  static Future<T> track<T>(String label, Future<T> Function() action) async {
    final lease = begin(label);
    try { return await action(); } finally { lease.close(); }
  }
}
class ActivityLease {
  ActivityLease._(this.label);
  final String label;
  double? progress;
  bool _closed = false;
  final Stopwatch _clock = Stopwatch()..start();
  Duration _lastUpdate = Duration.zero;
  Duration get elapsed => _clock.elapsed;
  Duration get sinceUpdate => elapsed - _lastUpdate;
  String? checkpoint, operation;
  bool cancellationRequested = false;

  void beginStage(int stage, int total, String name) {
    if (_closed) return;
    checkpoint = 'Checkpoint $stage/$total · $name';
    describe('Starting checkpoint');
  }

  void describe(String message) {
    if (_closed) return;
    operation = message;
    _lastUpdate = elapsed;
    GlobalActivity._publish();
  }

  void requestCancellation() {
    if (_closed) return;
    cancellationRequested = true;
    GlobalActivity._publish();
  }
  void update(double value) {
    if (_closed || !value.isFinite) return;
    final next = value.clamp(0.0, 1.0).toDouble();
    if (progress == null || next > progress!) progress = next;
    _lastUpdate = elapsed;
    GlobalActivity._publish();
  }
  void close() {
    if (_closed) return;
    _closed = true;
    _clock.stop();
    GlobalActivity._leases.remove(this);
    GlobalActivity._publish();
  }
}

String activityTime(Duration duration) {
  final seconds = duration.inSeconds;
  if (seconds < 60) return '${seconds}s';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '${minutes}m ${seconds % 60}s';
  return '${minutes ~/ 60}h ${minutes % 60}m';
}

/// Process CPU as a fraction of the sum of logical CPU capacity. No system-wide
/// CPU reading is implied. Reject reset counters, invalid time and core count.
double? appCpuPercent(int beforeMs, int afterMs, int elapsedMs, int cores) {
  if (beforeMs < 0 || afterMs < beforeMs || elapsedMs <= 0 || cores <= 0) return null;
  return (100 * (afterMs-beforeMs) / elapsedMs / cores).clamp(0.0, 100.0).toDouble();
}
String resourceSize(int? bytes) {
  if (bytes == null || bytes < 0) return '—';
  if (bytes >= 1073741824) return '${(bytes/1073741824).toStringAsFixed(1)} GiB';
  return '${(bytes/1048576).toStringAsFixed(0)} MiB';
}

/// Set while the fullscreen camera is open: hides the perf strip
/// (job progress still shows) so it never competes with capture controls.
final ValueNotifier<bool> cameraFullscreen = ValueNotifier(false);

class GlobalStatus extends StatefulWidget {
  const GlobalStatus({super.key, required this.child});
  final Widget child;
  @override
  State<GlobalStatus> createState() => _GlobalStatusState();
}

class _GlobalStatusState extends State<GlobalStatus> with WidgetsBindingObserver {
  static const channel = MethodChannel('hdrer/resources');
  final clock = Stopwatch()..start();
  Timer? timer;
  bool pending = false, foreground = true, details = false;
  int? lastCpu, lastTime, ram, peak, totalRam, availableRam, free, totalStorage, gpuBusy;
  double? cpu;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    cameraFullscreen.addListener(_onCameraFullscreen);
    start();
  }

  void _onCameraFullscreen() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    cameraFullscreen.removeListener(_onCameraFullscreen);
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void start() {
    timer?.cancel();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => sample());
    unawaited(sample());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    lastCpu = lastTime = null;
    if (foreground) {
      start();
    } else {
      timer?.cancel();
    }
  }

  Future<void> sample() async {
    if (!mounted || !foreground || pending) return;
    pending = true;
    int? rss, maxRss;
    try {
      rss = ProcessInfo.currentRss;
      maxRss = ProcessInfo.maxRss;
    } catch (_) {}
    Map<Object?, Object?> data = {};
    try {
      data = await channel.invokeMapMethod<Object?, Object?>('sample').timeout(const Duration(seconds: 2)) ?? {};
    } catch (_) {
      // Desktop/unsupported bridge: retain actual process memory only.
    } finally {
      pending = false;
    }
    if (!mounted || !foreground) return;
    final now = clock.elapsedMilliseconds;
    int? number(String key) {
      final value = data[key];
      return value is num && value.isFinite && value >= 0 ? value.toInt() : null;
    }
    final current = number('cpuMs');
    final prior = lastCpu, priorTime = lastTime;
    setState(() {
      cpu = current == null || prior == null || priorTime == null ? null :
        appCpuPercent(prior, current, now-priorTime, Platform.numberOfProcessors);
      lastCpu = current; lastTime = current == null ? null : now;
      ram = rss; peak = maxRss;
      totalRam = number('totalRam'); availableRam = number('availableRam');
      free = number('freeBytes'); totalStorage = number('totalBytes');
      gpuBusy = number('gpuBusyPercent');
    });
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final theme = Theme.of(context);
    return Column(children: [
      Expanded(child: keyboard ? widget.child : MediaQuery.removePadding(
        context: context, removeBottom: true, child: widget.child)),
      ValueListenableBuilder<List<ActivityLease>>(valueListenable: GlobalActivity.active,
        builder: (context, jobs, _) {
          final job = jobs.isEmpty ? null : jobs.last;
          return Material(color: theme.colorScheme.surfaceContainerHigh,
            child: SafeArea(top: false, bottom: !keyboard, child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (job != null) ...[
                  Semantics(label: job.label, child: LinearProgressIndicator(value: job.progress, minHeight: 3)),
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    child: Text('${job.label}${job.progress == null ? '' : ' · ~${(job.progress!*100).round()}%'}${jobs.length > 1 ? ' · ${jobs.length} tasks' : ''} · ${activityTime(job.elapsed)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall)),
                  if (!keyboard && job.checkpoint != null)
                    Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(job.checkpoint!, style: theme.textTheme.labelSmall),
                        if (job.operation != null)
                          Text(job.operation!, maxLines: 2, overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        Text(job.sinceUpdate.inSeconds >= 15
                          ? 'No engine update for ${activityTime(job.sinceUpdate)} · native work may still be running'
                          : 'Last engine update ${activityTime(job.sinceUpdate)} ago',
                          textAlign: TextAlign.center, style: theme.textTheme.labelSmall),
                      ])),
                  if (job.cancellationRequested)
                    Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                      child: Text('Cancellation requested · waiting for a safe engine boundary',
                        textAlign: TextAlign.center, style: theme.textTheme.labelSmall)),
                ],
                if (!keyboard && !cameraFullscreen.value) InkWell(
                  onTap: () => setState(() => details = !details),
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Row(children: [
                        Expanded(child: Text('CPU ${cpu == null ? '—' : '${cpu!.toStringAsFixed(0)}%'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall)),
                        Expanded(child: Text('RAM ${resourceSize(ram)}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall)),
                        Expanded(child: Text('GPU ${gpuBusy == null ? '—' : '$gpuBusy%'}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall)),
                        Expanded(child: Text('Free ${resourceSize(free)}',
                          textAlign: TextAlign.end, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall)),
                        const SizedBox(width: 4),
                        Icon(details ? Icons.expand_more : Icons.expand_less, size: 14),
                      ]),
                      if (details) ...[
                        Text('App CPU · all ${Platform.numberOfProcessors} logical cores · App RAM (RSS)',
                          style: theme.textTheme.labelSmall),
                        Text('GPU ${gpuBusy == null ? 'unavailable' : '$gpuBusy%'} utilization · Peak ${resourceSize(peak)} · Device RAM ${resourceSize(totalRam)}${availableRam == null ? '' : ' · Available ${resourceSize(availableRam)}'}',
                          style: theme.textTheme.labelSmall),
                        Text('App volume: ${resourceSize(free)} free / ${resourceSize(totalStorage)} total',
                          style: theme.textTheme.labelSmall),
                      ],
                    ])),
                ),
              ],
            )),
          );
        }),
    ]);
  }
}
