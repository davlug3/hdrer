import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart' as pkgffi;

/// Merges timestamp-prefixed log chunks into one chronological text.
/// Lines are ISO-timestamp prefixed by every writer in this system, so a
/// lexicographic sort is chronological; unprefixed lines (native frames)
/// keep stable relative order within their chunk via sort stability of
/// equal prefixes is not guaranteed — callers pass whole files.
String mergeTimestampedLogs(Iterable<String> chunks) {
  final lines = <String>[];
  for (final chunk in chunks) {
    for (final line in chunk.split('\n')) {
      if (line.isNotEmpty) lines.add(line);
    }
  }
  lines.sort();
  return lines.join('\n');
}

typedef _CrashInstallNative = ffi.Int32 Function(ffi.Pointer<ffi.Char>);
typedef _CrashInstallDart = int Function(ffi.Pointer<ffi.Char>);
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Private, bounded app diagnostic history. No photo contents or system logcat.
/// Error text is redacted on a best-effort basis; review before sharing.
class DiagnosticLog {
  DiagnosticLog(this.directory, {this.limit = 512 * 1024});
  static DiagnosticLog? current;
  static bool previousCrash = false;
  static String? crashSummary;
  final Directory directory;
  final int limit;

  static Future<void> initialize() async {
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/diagnostics');
      await dir.create(recursive: true);
      current = DiagnosticLog(dir);
      _detectCrashes(dir);
      _installNativeCrashHandler(dir);
      await _recordPreviousExit();
      event('app', 'Session started • ${Platform.operatingSystem} ${Platform.operatingSystemVersion} • ${Platform.numberOfProcessors} logical CPUs');
    } catch (_) {
      // A diagnostics storage failure must never prevent using the app.
    }
  }

  static void _detectCrashes(Directory dir) {
    try {
      for (final entry in [('kotlin-crash.log', 'Kotlin crash'), ('native-crash.log', 'Native crash')]) {
        final file = File('${dir.path}/${entry.$1}');
        if (!file.existsSync() || file.lengthSync() == 0) continue;
        final marker = File('${dir.path}/${entry.$1}.seen');
        final stamp = file.lengthSync().toString();
        if (marker.existsSync() && marker.readAsStringSync() == stamp) continue;
        previousCrash = true;
        crashSummary ??= entry.$2;
        try {
          final content = file.readAsStringSync();
          event(entry.$1 == 'kotlin-crash.log' ? 'kotlin-crash' : 'native-crash',
              content.length > 1400 ? content.substring(0, 1400) : content);
        } catch (_) {}
        marker.writeAsStringSync(stamp, flush: true);
      }
    } catch (_) {
      // Crash detection must never prevent app startup.
    }
  }

  static void _installNativeCrashHandler(Directory dir) {
    try {
      final lib = Platform.isIOS
          ? ffi.DynamicLibrary.process()
          : ffi.DynamicLibrary.open('libhdrer_core.so');
      final install = lib.lookupFunction<_CrashInstallNative, _CrashInstallDart>('hdrer_crash_install');
      final ptr = '${dir.path}/native-crash.log'.toNativeUtf8();
      try {
        install(ptr.cast<ffi.Char>());
      } finally {
        pkgffi.malloc.free(ptr);
      }
    } catch (_) {
      // Native handler unavailable on this build; Dart/Kotlin logs remain.
    }
  }

  static Future<void> _recordPreviousExit() async {
    if (!Platform.isAndroid) return;
    try {
      final exit = await const MethodChannel('hdrer/diagnostics')
          .invokeMapMethod<String, dynamic>('previousExit');
      if (exit == null) return;
      final stamp = exit['timestamp'] as int;
      final marker = File('${current!.directory.path}/last-exit.txt');
      if (marker.existsSync() && marker.readAsStringSync() == '$stamp') return;
      const reasons = {1: 'self exit', 2: 'signal', 3: 'low memory',
        4: 'Java crash', 5: 'native crash', 6: 'ANR', 7: 'initialization failure',
        8: 'permission change', 9: 'excessive resource usage',
        10: 'user requested', 11: 'user stopped'};
      final reason = reasons[exit['reason']] ?? 'unknown';
      event('previous-exit', 'time=${DateTime.fromMillisecondsSinceEpoch(stamp, isUtc: true)}; reason=$reason (${exit['reason']}); status=${exit['status']}; RSS=${exit['rssKiB']} KiB; PSS=${exit['pssKiB']} KiB; importance=${exit['importance']}');
      marker.writeAsStringSync('$stamp', flush: true);
    } catch (e) {
      event('diagnostics', 'Previous exit unavailable: $e');
    }
  }

  static void event(String area, String message) => current?.append(area, message);

  static void resources() {
    try {
      event('resources', 'RSS=${ProcessInfo.currentRss ~/ 1048576} MiB; peak RSS=${ProcessInfo.maxRss ~/ 1048576} MiB');
    } catch (_) {}
  }

  static String sanitize(String message) {
    // Keep technical messages while removing absolute file paths and URLs.
    final result = message
        .replaceAll(RegExp(r'https?://[^\s]+'), '[url]')
        .replaceAll(RegExp(r'(?:[A-Za-z]:\\|/)(?:[^\s,;)\]}\r\n]+[\\/])+[^\s,;)\]}\r\n]*'), '[path]')
        .replaceAll(RegExp(r'[^\s,;()]+\.(?:dng|raw|cr2|cr3|nef|arw|raf|orf|rw2|jpg|jpeg|png|tiff?|heic|webp)', caseSensitive: false), '[photo]')
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ');
    return result.length > 1600 ? result.substring(0, 1600) : result;
  }

  File get _active => File('${directory.path}/session.log');
  File get _previous => File('${directory.path}/session.previous.log');

  void append(String area, String message) {
    try {
      final line = '${DateTime.now().toUtc().toIso8601String()} [${sanitize(area)}] ${sanitize(message)}\n';
      final bytes = utf8.encode(line);
      if (bytes.length > limit) return;
      directory.createSync(recursive: true);
      if (_active.existsSync() && _active.lengthSync() + bytes.length > limit) {
        if (_previous.existsSync()) _previous.deleteSync();
        _active.renameSync(_previous.path);
      }
      _active.writeAsBytesSync(bytes, mode: FileMode.append, flush: true);
    } catch (_) {
      // Storage exhaustion and errors must never crash the renderer.
    }
  }

  List<File> get _allFiles => [
        _previous,
        _active,
        File('${directory.path}/kotlin.log'),
        File('${directory.path}/kotlin-crash.log'),
        File('${directory.path}/native-crash.log'),
      ];

  String snapshot() => mergeTimestampedLogs([
        for (final file in _allFiles)
          if (file.existsSync()) file.readAsStringSync(),
      ]);

  void clear() {
    for (final file in _allFiles) {
      if (file.existsSync()) file.deleteSync();
    }
    for (final marker in directory.listSync().whereType<File>()) {
      if (marker.path.endsWith('.seen')) marker.deleteSync();
    }
    previousCrash = false;
    crashSummary = null;
  }

  Future<File> export(Directory destination) async {
    // Generate a new file, never overwrite an earlier diagnostic report.
    final stamp = DateTime.now().toUtc().microsecondsSinceEpoch;
    final file = File('${destination.path}/HDRer-diagnostics-$stamp.txt');
    final contents = snapshot();
    await file.create(exclusive: true);
    try {
      await file.writeAsString(contents, flush: true);
      return file;
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }
}
