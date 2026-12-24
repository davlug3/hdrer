import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

String numberText(double value) => double.parse(value.toStringAsPrecision(10))
    .toString().replaceFirst(RegExp(r'\.0$'), '');

Future<double?> enterValue(BuildContext context, String label, double value,
    double min, double max, {double factor = 1, String unit = ''}) {
  final initial = numberText(value * factor);
  var text = initial;
  String? error;
  return showDialog<double>(context: context, builder: (dialog) =>
    StatefulBuilder(builder: (context, refresh) {
      void submit() {
        final n = double.tryParse(text.trim().replaceAll(',', '.'));
        final v = text == initial ? value : (n ?? double.nan) / factor;
        if (!v.isFinite || v < min || v > max) {
          refresh(() => error = 'Enter ${numberText(min*factor)} to ${numberText(max*factor)}');
          return;
        }
        Navigator.pop(dialog, v);
      }
      return AlertDialog(title: Text(label), scrollable: true,
        content: TextFormField(initialValue: initial, autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          decoration: InputDecoration(suffixText: unit, errorText: error),
          onChanged: (s) => text = s, onFieldSubmitted: (_) => submit()),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: submit, child: const Text('Set')),
        ]);
    }));
}

// Presets contain settings only. Never persist file paths or history here.
Future<Map<String, dynamic>?> presets(BuildContext context, String group,
    Map<String, Object> current) async {
  final key = 'hdrer.presets.v1.$group';
  final prefs = await SharedPreferences.getInstance();
  final data = jsonDecode(prefs.getString(key) ?? '{}') as Map<String, dynamic>;
  if (!context.mounted) return null;
  String name = '';
  String? error;
  bool writing = false;
  return showDialog<Map<String, dynamic>>(context: context, builder: (dialog) =>
    StatefulBuilder(builder: (context, refresh) {
      Future<void> store(String label, {bool remove = false}) async {
        if (writing) return;
        if (label.isEmpty) {
          refresh(() => error = 'Enter a name');
          return;
        }
        if (data.containsKey(label)) {
          final verb = remove ? 'Delete' : 'Replace';
          final ok = await showDialog<bool>(context: context, builder: (c) =>
            AlertDialog(title: Text('$verb “$label”?'), actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(verb)),
            ]));
          if (ok != true || !context.mounted) return;
        }
        refresh(() => writing = true);
        try {
          final next = Map<String, dynamic>.from(data);
          if (remove) { next.remove(label); } else { next[label] = current; }
          if (!await prefs.setString(key, jsonEncode(next))) throw StateError('Storage unavailable');
          if (!context.mounted) return;
          if (!remove) { Navigator.pop(dialog); return; }
          refresh(() { data.remove(label); writing = false; });
        } catch (_) {
          if (context.mounted) refresh(() { error = 'Could not save presets'; writing = false; });
        }
      }
      return AlertDialog(scrollable: true, title: const Text('Presets'),
        content: SizedBox(width: 330, child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(maxLength: 60, onChanged: (s) => name = s.trim(),
            decoration: InputDecoration(labelText: 'Preset name', errorText: error),
            onSubmitted: (_) => store(name)),
          FilledButton.icon(onPressed: writing ? null : () => store(name),
            icon: const Icon(Icons.bookmark_add_outlined), label: const Text('Save current settings')),
          if (data.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 14),
            child: Text('Tap a preset to apply it')),
          for (final label in data.keys.toList()..sort())
            ListTile(contentPadding: EdgeInsets.zero, title: Text(label),
              onTap: writing ? null : () => Navigator.pop(dialog, data[label]),
              trailing: IconButton(tooltip: 'Delete $label', icon: const Icon(Icons.delete_outline),
                onPressed: writing ? null : () => store(label, remove: true))),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))]);
    }));
}
