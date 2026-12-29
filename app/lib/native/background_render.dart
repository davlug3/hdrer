import 'dart:io';
import 'package:flutter/services.dart';

/// A user-started Android foreground-processing lease. The platform retains
/// the current Flutter engine and a partial wake lock only while this lease
/// exists. iOS retains its existing foreground-only rendering behavior.
class BackgroundRender {
  static const channel = MethodChannel('hdrer/background-processing');
  final int id;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastUpdate = -1000;
  bool _finished = false;
  String? interruptionReason;

  BackgroundRender._(this.id);

  static Future<BackgroundRender?> start(String label, {
    void Function(String reason)? onInterrupted,
    bool? android,
  }) async {
    if (!(android ?? Platform.isAndroid)) return null;
    try {
      final id = await channel.invokeMethod<int>('start', {'label': label});
      if (id == null || id <= 0) throw StateError('No background processing lease.');
      final render = BackgroundRender._(id);
      channel.setMethodCallHandler((call) async {
        if (call.method == 'interrupted' && call.arguments is Map) {
          final arguments = call.arguments as Map;
          if (arguments['id'] == id && !render._finished) {
            final reason = arguments['reason']?.toString() ?? 'Background processing interrupted.';
            render.interruptionReason = reason;
            onInterrupted?.call(reason);
          }
        }
      });
      return render;
    } on PlatformException catch (e) {
      throw StateError('Could not start background processing: ${e.message ?? e.code}. Reopen HDRer and retry.');
    } on MissingPluginException {
      throw StateError('Background processing bridge is unavailable. Update HDRer and retry.');
    }
  }

  void ensureActive() {
    if (interruptionReason != null) throw StateError(interruptionReason!);
    if (_finished) throw StateError('Background processing has ended.');
  }

  Future<void> bindProject(String path) async {
    ensureActive();
    // The service can request safe cancellation by writing the native
    // checkpoint flag even if Flutter is temporarily detached from its UI.
    await channel.invokeMethod<void>('project', {'id': id, 'path': path});
    ensureActive();
  }

  Future<void> update({String? detail, double? progress, bool force = false}) async {
    if (_finished || interruptionReason != null) return;
    final now = _clock.elapsedMilliseconds;
    if (!force && now - _lastUpdate < 1000) return;
    _lastUpdate = now;
    try {
      await channel.invokeMethod<void>('update', {
        'id': id, 'detail': detail, 'progress': progress, 'force': force,
      });
    } catch (_) {
      // Notification updates are advisory and must not fail native rendering.
    }
  }

  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    _clock.stop();
    try {
      await channel.invokeMethod<void>('finish', {'id': id});
    } finally {
      channel.setMethodCallHandler(null);
    }
  }
}
