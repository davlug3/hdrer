import 'dart:io';
import 'dart:convert';

/// Best-effort status from the native project writer. Not a checkpoint or a
/// progress estimate. A missing/invalid file never blocks processing.
class NativeProgressReport {
  const NativeProgressReport(this.stage, this.serial, this.message);
  final int stage;
  final String serial, message;

  static NativeProgressReport? parse(String raw) {
    if (raw.length > 1024) return null;
    final lines = raw.trimRight().split('\n');
    if (lines.length != 3) return null;
    final stage = int.tryParse(lines[0]);
    if (stage == null || stage < 0 || stage > 4 ||
        !RegExp(r'^-?\d+-\d+$').hasMatch(lines[1]) ||
        lines[2].isEmpty || lines[2].length > 300) {
      return null;
    }
    return NativeProgressReport(stage, lines[1], lines[2]);
  }

  static Future<NativeProgressReport?> read(String root) async {
    RandomAccessFile? file;
    try {
      file = await File('$root/.flutter-status').open();
      final bytes = await file.read(1025);
      if (bytes.length > 1024) return null;
      return parse(utf8.decode(bytes));
    } catch (_) {
      return null;
    } finally {
      try { await file?.close(); } catch (_) {}
    }
  }
}
