import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

String numberText(double value) => double.parse(value.toStringAsPrecision(10))
    .toString().replaceFirst(RegExp(r'\.0$'), '');

Future<double?> enterValue(BuildContext context, String label, double value,
    double min, double max, {double factor = 1, String unit = '', double reset = 0}) {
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
          TextButton(onPressed: () => Navigator.pop(dialog, reset.clamp(min,max).toDouble()),
            child: const Text('Reset')),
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
  String filter = '';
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
      Future<void> manage(String label, bool duplicate) async {
        var proposed = duplicate ? '$label copy' : label;
        final renamed = await showDialog<String>(context: context,builder:(c)=>AlertDialog(
          scrollable:true,title:Text(duplicate?'Duplicate preset':'Rename preset'),
          content:TextFormField(autofocus:true,initialValue:proposed,maxLength:60,onChanged:(s)=>proposed=s.trim()),
          actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('Cancel')),
            FilledButton(onPressed:()=>Navigator.pop(c,proposed),child:const Text('Save'))]));
        if(!context.mounted||renamed==null)return;
        if(renamed.isEmpty||data.containsKey(renamed)){
          refresh(()=>error='Choose an unused preset name');
          return;
        }
        final next=Map<String,dynamic>.from(data)..[renamed]=data[label];
        if(!duplicate)next.remove(label);
        refresh(()=>writing=true);
        try {
          if(!await prefs.setString(key,jsonEncode(next)))throw StateError('Storage unavailable');
          if(context.mounted)refresh((){data..clear()..addAll(next);writing=false;error=null;});
        } catch(_){if(context.mounted)refresh((){error='Could not save presets';writing=false;});}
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
          if(data.length>4)TextField(decoration:const InputDecoration(hintText:'Search presets'),
            onChanged:(v)=>refresh(()=>filter=v.toLowerCase())),
          for (final label in data.keys.where((n)=>n.toLowerCase().contains(filter)).toList()..sort())
            ListTile(contentPadding: EdgeInsets.zero, title: Text(label),
              onTap: writing ? null : () => Navigator.pop(dialog, data[label]),
              trailing: PopupMenuButton<String>(enabled:!writing,tooltip:'Manage $label',
                itemBuilder:(_)=>[for(final action in ['Rename','Duplicate','Delete'])
                  PopupMenuItem(value:action,child:Text(action))],
                onSelected:(action){
                  if(action=='Delete'){store(label,remove:true);}else{manage(label,action=='Duplicate');}
                })),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close'))]);
    }));
}
