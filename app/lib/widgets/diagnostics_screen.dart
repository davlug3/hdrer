import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../diagnostic_log.dart';

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  Timer? timer;
  String recent = 'No diagnostics recorded.';
  String? error;

  @override
  void initState() {
    super.initState();
    refresh();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  void refresh() {
    if (!mounted) return;
    try {
      final log = DiagnosticLog.current?.snapshot() ?? '';
      final lines = log.trimRight().split('\n');
      final data = lines.reversed.take(200).toList().reversed.join('\n');
      if (data != recent || error != null) {
        setState(() {
          recent = data.isEmpty ? 'No diagnostics recorded.' : data;
          error = null;
        });
      }
    } catch (_) {
      setState(() => error = 'Could not read local diagnostics.');
    }
  }

  Future<void> export() async {
    final log = DiagnosticLog.current;
    if (log == null) return;
    try {
      final stamp = DateTime.now().toUtc().microsecondsSinceEpoch;
      final chosen = await FilePicker.platform.saveFile(
        dialogTitle: 'Save diagnostic report',
        fileName: 'HDRer-diagnostics-$stamp.txt',
        type: FileType.custom, allowedExtensions: ['txt'],
        bytes: Uint8List.fromList(utf8.encode(log.snapshot())),
      );
      if (chosen == null) return;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Diagnostic report saved.')));
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to export diagnostics.');
    }
  }

  Future<void> clear() async {
    final yes = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('Clear diagnostic history?'),
        content: const Text('Photos and projects will be kept.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear')),
        ]));
    if (yes != true || !mounted) return;
    try { DiagnosticLog.current?.clear(); refresh(); }
    catch (_) { setState(() => error = 'Could not clear diagnostics.'); }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Diagnostics')),
    body: SafeArea(child: ListView(padding: const EdgeInsets.all(16), children: [
      const Text('App-only camera and processing events. Logs stay on this device until you export them. Review the report before sharing.'),
      const SizedBox(height: 12),
      if (DiagnosticLog.previousCrash) ...[
        Card(
          color: Theme.of(context).colorScheme.errorContainer,
          child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
            Icon(Icons.crash_outlined, color: Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(child: Text(
              'Previous session crashed (${DiagnosticLog.crashSummary ?? 'see log below'}). '
              'Export this report and send it to the developer — it contains the stack trace.',
              style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer))),
          ])),
        ),
        const SizedBox(height: 12),
      ],
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(onPressed: DiagnosticLog.current == null ? null : export,
          icon: const Icon(Icons.save_alt), label: const Text('Export TXT')),
        OutlinedButton(onPressed: DiagnosticLog.current == null ? null : clear, child: const Text('Clear logs')),
        TextButton(onPressed: refresh, child: const Text('Refresh')),
        OutlinedButton.icon(
          onPressed: () async {
            final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
              title: const Text('Simulate crash?'),
              content: const Text('The app will terminate immediately. On relaunch, Diagnostics should show the recorded Kotlin crash. Use this only to verify crash logging.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Simulate')),
              ]));
            if (ok != true || !mounted) return;
            try {
              await const MethodChannel('hdrer/diagnostics').invokeMethod<void>('simulateCrash');
            } catch (_) {
              // The platform side terminates the process; reaching here
              // means the simulation channel is unavailable.
              if (mounted) setState(() => error = 'Crash simulation unavailable on this build.');
            }
          },
          icon: const Icon(Icons.bug_report_outlined), label: const Text('Simulate crash (debug)')),
      ]),
      const SizedBox(height: 12),
      if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      const Text('Latest 200 lines • maximum 1 MiB stored'),
      const SizedBox(height: 8),
      SelectableText(recent, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
    ])),
  );
}
