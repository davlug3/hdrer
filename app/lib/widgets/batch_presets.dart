import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../studio_workflow_models.dart';
import '../development_settings.dart';
import 'edit_controls.dart';
import 'resettable_slider.dart';

const _sections = ['Light','Levels','Curves','Color','Detail','Effects','HDR tone','Masks','Geometry','Legacy corrections'];

ImportedPhotoItem copySections(ImportedPhotoItem photo, DevelopmentSettings source,
    PhotoAdjustments? base, Set<String> sections, double amount) {
  final old = photo.rendition;
  final v = [...old.grade.values];
  final neutral = Grade.neutral.values;
  for (var i=0; i<v.length; i++) {
    final group = i<3?'Levels':i<7?'Color':i<12?'Detail':i<14?'Effects':
        i==14?'HDR tone':i<18?'Color':i<38?'Curves':'Color';
    if(sections.contains(group)) {
      v[i] = amount==1 ? source.grade.values[i] : neutral[i]*(1-amount)+amount*source.grade.values[i];
    }
  }
  var grade = Grade.parse(v);
  for (var i=0;i<4;i++) {
    final copying=sections.contains('Curves');
    final line=[...(copying?source:old).grade.lines[i]];
    if(line.isEmpty)continue;
    if(copying) {
      for(int j=1;j<line.length;j+=2){line[j]=line[j-1]*(1-amount)+line[j]*amount;}
    }
    grade=grade.withLine(i,line);
  }
  final maskGrade = (sections.contains('Masks') ? source : old).grade;
  grade=grade.withLayers([
    for(var i=0;i<maskGrade.layers.length;i++)
      if(sections.contains('Masks') && maskGrade.link(i)<0)
        [...maskGrade.layers[i]]..[9]=maskGrade.layers[i][9]*amount
      else maskGrade.layers[i],
  ], links: maskGrade.maskLinks);
  final light=sections.contains('Light');
  final next=old.copyWith(grade:grade,ev:light?source.ev*amount:null,
    contrast:light?source.contrast*amount:null,highlights:light?source.highlights*amount:null,
    shadows:light?source.shadows*amount:null,blacks:light?source.blacks*amount:null,
    whites:light?source.whites*amount:null,tone:sections.contains('HDR tone')?source.tone:null);
  final row=photo.adjustments.values;
  if(base!=null) {
    final data=base.values;
    for(int i=0;i<row.length;i++){
      if(sections.contains(i==16||i>=28?'Geometry':'Legacy corrections'))row[i]=data[i];
    }
  }
  return photo.withAdjustments(PhotoAdjustments.fromValues(row))..rendition=next;
}

Future<Map<int,ImportedPhotoItem>?> batchPresets(BuildContext context,List<ImportedPhotoItem> photos) async {
  final prefs=await SharedPreferences.getInstance();
  if(!context.mounted)return null;
  final library=jsonDecode(prefs.getString('hdrer.presets.v1.development')??'{}') as Map<String,dynamic>;
  final sources=<String, Map<String,dynamic>>{
    for(final name in library.keys.toList()..sort()) 'Preset · $name':library[name] as Map<String,dynamic>,
    for(int i=0;i<photos.length;i++) if(photos[i].edited) 'Photo ${i+1} · ${photos[i].fileName}':
      {'recipe':photos[i].rendition.nativeRecipe,'base':photos[i].adjustments.values},
  };
  if(sources.isEmpty){
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Edit a photo or save a preset first.')));
    return null;
  }
  String source=sources.keys.first;
  final selected=<int>{}, sections=_sections.take(7).toSet();
  final all=List.generate(photos.length,(i)=>i);
  final angles=photos.map((p)=>p.angleLabel).toSet();
  double amount=1;
  return showDialog<Map<int,ImportedPhotoItem>>(context:context,builder:(dialog)=>
    StatefulBuilder(builder:(context,refresh){
      final row=sources[source]!;
      final base=row['base']==null?null:PhotoAdjustments.fromValues((row['base'] as List).cast<num>());
      final edit=DevelopmentSettings.parse(row['recipe'] as String);
      return AlertDialog(scrollable:true,title:const Text('Apply to photos'),
        insetPadding:const EdgeInsets.symmetric(horizontal:12,vertical:20),
        content: SizedBox(width:460,child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          DropdownButton<String>(value:source,isExpanded:true,
            items:[for(final name in sources.keys)DropdownMenuItem(value:name,child:Text(name,overflow:TextOverflow.ellipsis))],
            onChanged:(name){if(name!=null)refresh((){source=name;sections.removeAll(['Geometry','Legacy corrections']);});}),
          const Text('Replace only the selected settings'),
          Wrap(spacing:4,children:[
            for(final title in _sections)if(base!=null||!['Geometry','Legacy corrections'].contains(title))
              FilterChip(label:Text(title),selected:sections.contains(title),
                onSelected:(v)=>refresh((){if(v){sections.add(title);}else{sections.remove(title);}})),
          ]),
          Row(children:[const Expanded(child:Text('Preset strength')),
            TextButton(onPressed:() async {
              final v=await enterValue(context,'Preset strength',amount,0,1,factor:100,unit:'%',reset:1);
              if(context.mounted&&v!=null)refresh(()=>amount=v);
            },child:Text('${(amount*100).toStringAsFixed(1)}%'))]),
          ResettableSlider(value:amount,defaultValue:1,onChanged:(v)=>refresh(()=>amount=v)),
          const Text('Strength scales from neutral. Geometry, tone operator and legacy corrections copy exactly.'),
          Wrap(spacing:4,children:[
            TextButton(onPressed:()=>refresh(()=>selected.addAll(all)),child:const Text('All photos')),
            TextButton(onPressed:()=>refresh(selected.clear),child:const Text('Clear')),
            for(final angle in angles)ActionChip(label:Text(angle),onPressed:()=>refresh((){
              final group=all.where((i)=>photos[i].angleLabel==angle);
              if(group.every(selected.contains)){selected.removeAll(group);}else{selected.addAll(group);}
            })),
          ]),
          for(final i in all)CheckboxListTile(dense:true,contentPadding:EdgeInsets.zero,value:selected.contains(i),
            title:Text('${i+1} · ${photos[i].fileName}',overflow:TextOverflow.ellipsis),
            subtitle:Text('${photos[i].angleLabel} · ${photos[i].exposureLabel}'),
            onChanged:(v)=>refresh((){if(v==true){selected.add(i);}else{selected.remove(i);}})),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(dialog),child:const Text('Cancel')),
          FilledButton(onPressed:selected.isEmpty||sections.isEmpty?null:(){
            Navigator.pop(dialog,<int,ImportedPhotoItem>{
              for(final i in selected)i:copySections(photos[i],edit,base,sections,amount),
            });
          },child:Text('Apply to ${selected.length}')),
        ]);
    }));
}
