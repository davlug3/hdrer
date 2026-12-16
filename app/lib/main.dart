import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'native/engine.dart';
import 'lens_profile.dart';
import 'raw_formats.dart';
import 'pro_camera.dart';
import 'saved_captures.dart';

void main() => runApp(const StudioApp());
class StudioApp extends StatelessWidget {
  const StudioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title:'HDRer Studio',
    theme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal),useMaterial3:true),
    darkTheme:ThemeData(colorScheme:ColorScheme.fromSeed(seedColor:Colors.teal,brightness:Brightness.dark),useMaterial3:true),
    home:const Studio());
}
class Studio extends StatefulWidget {
  const Studio({super.key});
  @override
  State<Studio> createState()=>_StudioState();
}
class _StudioState extends State<Studio> {
  final groups=<List<String>>[];
  final focal=TextEditingController();
  final lens=TextEditingController();
  bool calibrated=false, processing=false;
  int previewRevision=0;
  int projection=-1, stack=-1, method=1, completed=0, tab=0;
  String? root;
  List<String> projects=[];
  bool busy=false;
  double progress=0;
  String status='Import exposure brackets to start.';
  final stages=['Register photos','Calibrate response','Merge / stitch','Write master','Generate preview'];
  Future<Directory> directory() async {
    final d=Directory('${(await getApplicationDocumentsDirectory()).path}/projects');
    return d.create(recursive:true);
  }
  @override
  void initState(){super.initState(); refresh();}
  @override
  void dispose(){focal.dispose();lens.dispose();super.dispose();}
  Future<void> refresh() async {
    final d=await directory();
    final entries=await d.list(followLinks:false).where((e)=>e is Directory && File('${e.path}/project.txt').existsSync()).toList();
    if(mounted)setState(()=>projects=entries.map((e)=>e.path).toList()..sort());
  }
  Future<void> task(Future<void> Function() action) async {
    if(busy)return;
    setState((){busy=true;progress=0;});
    try{await action();}catch(e){if(mounted)setState(()=>status=e.toString());}
    finally{if(mounted)setState(()=>busy=false);}
  }
  final cameraSettings = CameraSettings();
  Future<void> camera({bool saved=false}) => task(() async {
    if(!saved && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    final remaining = 64 - groups.fold<int>(0,(n,g)=>n+g.length);
    final canAdd = (groups.isEmpty || method==2) && groups.length<16 &&
        (stack<0 || groups.isEmpty) && remaining >= (stack>=0 || saved ? 2 : 3);
    if(!saved && !canAdd) {
      throw StateError('Start a new RAW project or remove incompatible angles first.');
    }
    final paths = await Navigator.of(context).push<List<String>>(MaterialPageRoute(
      builder: (_) => saved
        ? SavedCaptures(capacity: canAdd ? remaining : 0)
        : ProCamera(settings:cameraSettings,stack:stack>=0,remaining:remaining)));
    if(!mounted || paths==null) return;
    if(!canAdd || paths.length<2 || paths.length>16 || paths.length>remaining ||
        groups.expand((g)=>g).any(paths.contains)) {
      throw StateError('Check angle limits or remove the existing capture first.');
    }
    setState((){
      method=2;
      groups.add(paths);
      status='Added ${paths.length} RAW exposures. Review this angle before creating the project.';
    });
  });
  Future<void> add() => task(() async {
    if(method==2 && !Engine.hasRaw()) throw StateError('This build does not include LibRaw.');
    final picked=await FilePicker.platform.pickFiles(
      allowMultiple:true,
      type:method==2 ? FileType.any : FileType.custom,
      allowedExtensions:method==2 ? null : ['jpg','jpeg','png'],
    );
    if(picked==null)return;
    final paths=picked.files.map((f)=>f.path).whereType<String>().toList();
    if(paths.length!=picked.files.length) throw StateError('Some originals could not be read.');
    if(method==2 && picked.files.any((f)=>!supportedRawName(f.name))) {
      throw StateError('Choose DNG, NEF, ARW, CR2, CR3 or RAF originals.');
    }
    if(paths.length<2||paths.length>16||groups.length>=16||groups.fold<int>(0,(n,g)=>n+g.length)+paths.length>64)throw StateError('Use 2–16 photos per angle, at most 64 total.');
    setState(()=>groups.add(paths));
  });
  Future<void> analyze()=>task(() async {
    if(groups.isNotEmpty) throw StateError('Clear draft groups before analyzing unordered photos.');
    final picked=await FilePicker.platform.pickFiles(allowMultiple:true,type:FileType.custom,allowedExtensions:['jpg','jpeg','png']);
    if(picked==null)return;
    final paths=picked.files.map((f)=>f.path).whereType<String>().toList();
    if(paths.length!=picked.files.length||paths.length<2||paths.length>24) throw StateError('Select 2–24 readable photos.');
    final report=await Engine.analyze(paths);
    if(!mounted)return;
    setState((){
      groups.addAll(report['groups'] as List<List<String>>);
      status='Review suggested groups. Duplicates omitted: ${report['duplicates']}; ambiguous pairs: ${report['ambiguous']}. No original files deleted.';
    });
  });
  Future<void> exportFile(String name)=>task(() async {
    final path=root!;
    final source=File('$path/$name');
    if(!await source.exists())throw StateError('Generate this output first.');
    final folder=await FilePicker.platform.getDirectoryPath(dialogTitle:'Choose export folder');
    if(folder==null)return;
    final target=File('$folder/${name.split('/').last}');
    if(await target.exists())throw StateError('Destination exists. Choose another folder.');
    // Exclusive creation avoids silently replacing a file.
    await target.create(exclusive:true);
    try { await source.openRead().pipe(target.openWrite()); }
    catch(_) { await target.delete(); rethrow; }
    if(mounted)setState(()=>status='Exported to ${target.path}');
  });
  Future<void> cleanup(String path) async {
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Delete this project?'),content:const Text('Deletes all project copies and generated outputs. Original imported photos are not modified. Export results first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Delete project'))]));
    if(yes!=true)return;
    await task(()async{
      final base=await directory();
      final candidate=Directory(path);
      if(!projects.contains(path)||candidate.parent.path!=base.path||await FileSystemEntity.type(path,followLinks:false)!=FileSystemEntityType.directory)throw StateError('Not an app-owned project.');
      await candidate.delete(recursive:true);
      if(mounted)setState((){if(root==path){root=null;completed=0;}status='Project deleted.';});
      await refresh();
    });
  }
  Future<void> create()=>task(() async {
    final profile=stack<0&&projection>=0&&calibrated?parseLensProfile(lens.text):null;
    final f=profile!=null?0.0:focal.text.trim().isEmpty?0.0:double.tryParse(focal.text);
    if(groups.isEmpty || groups.length>16 || groups.any((g)=>g.length<2||g.length>16) || groups.fold<int>(0,(n,g)=>n+g.length)>64 || (stack>=0&&groups.length!=1) || (stack<0&&projection>=0&&(groups.length<2||f==null||!f.isFinite||(f!=0&&(f<.15||f>10)))))throw StateError('Check groups and focal ratio.');
    final path='${(await directory()).path}/project-${DateTime.now().microsecondsSinceEpoch}';
    await Engine.create(path,groups.map((g)=>List<String>.of(g)).toList(),method,stack>=0?-1:projection,f??0,stack,profile:profile);
    if(mounted)setState((){root=path;completed=0;groups.clear();tab=1;status='Project saved.';});
    await refresh();
  });
  Future<void> open(String path)=>task(() async {
    final n=await Engine.completed(path);
    if(mounted)setState((){root=path;completed=n;tab=1;status='Project opened.';});
  });
  Future<void> runStage()=>task(() async {
    final path=root!;
    final flag=File('$path/.flutter-cancel');
    if(await flag.exists())await flag.delete();
    if(mounted)setState(()=>processing=true);
    try{
      await Engine.run(path,completed,(p){if(mounted)setState(()=>progress=p.clamp(0,1).toDouble());});
      var message='Stage complete.';
      if(completed==2 && await File('$path/raw-profile.txt').exists()){
        var missing=0;
        var negative=0;
        await for(final entry in Directory('$path/merge').list()){
          if(entry is! File || !entry.uri.pathSegments.last.startsWith('raw-stats')) continue;
          for(final line in await entry.readAsLines()){
            final fields=line.split(' ');
            if(fields.first=='no_usable_exposure') missing+=int.parse(fields.last);
            if(fields.first=='negative_channels_clamped') negative+=int.parse(fields.last);
          }
        }
        if(missing>0) message+=' $missing angle pixels have no usable exposure and are masked. Try a shorter exposure.';
        if(negative>0) message+=' $negative negative color values were set to zero.';
      }
      if(mounted)setState(()=>status=message);
    }finally{
      if(mounted)setState((){processing=false;previewRevision++;});
      if(await flag.exists())await flag.delete();
      final n=await Engine.completed(path);
      if(mounted)setState(()=>completed=n);
    }
  });
  Future<void> reset(int stage) async {
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Reset generated stages?'),content:const Text('This removes generated results from this stage onward, but preserves source photos. Export first.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Reset'))]));
    if(yes==true)await task(()async{await Engine.reset(root!,stage);final n=await Engine.completed(root!);if(mounted)setState(()=>completed=n);});
  }
  @override
  Widget build(BuildContext context){
    final preview=root==null?null:File('$root/preview/preview.png');
    return Scaffold(appBar:AppBar(title:const Text('HDRer Studio')),bottomNavigationBar:NavigationBar(selectedIndex:tab,onDestinationSelected:busy?null:(n)=>setState(()=>tab=n),destinations:const [NavigationDestination(icon:Icon(Icons.add_photo_alternate_outlined),label:'New'),NavigationDestination(icon:Icon(Icons.tune),label:'Process'),NavigationDestination(icon:Icon(Icons.folder_outlined),label:'Projects')]),body:SafeArea(child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:760),child:ListView(padding:const EdgeInsets.all(20),children:[
      Text(status),if(busy)LinearProgressIndicator(value:progress==0?null:progress),
      if(tab==0)...[
        const SizedBox(height:20),
        DropdownButtonFormField<int>(initialValue:stack,decoration:const InputDecoration(labelText:'Workflow'),items:const [DropdownMenuItem(value:-1,child:Text('HDR panorama / brackets')),DropdownMenuItem(value:0,child:Text('SDR average')),DropdownMenuItem(value:1,child:Text('SDR consensus')),DropdownMenuItem(value:2,child:Text('SDR clean plate'))],onChanged:busy?null:(v)=>setState(()=>stack=v!)),
        SwitchListTile(
          title:const Text('Camera RAW (experimental)'),
          subtitle:Text(method==2
            ? 'DNG, NEF, ARW, CR2, CR3 and RAF. Supported variants only. Import each angle manually using the same camera, ISO and aperture. Clear all angles to change format.'
            : 'Use LibRaw for full-resolution linear processing.'),
          value:method==2,
          onChanged:busy||groups.isNotEmpty?null:(v)=>setState(()=>method=v?2:1),
        ),
        if(stack<0)...[
          DropdownButtonFormField<int>(initialValue:projection,decoration:const InputDecoration(labelText:'Projection'),items:const [DropdownMenuItem(value:-1,child:Text('Planar')),DropdownMenuItem(value:0,child:Text('Spherical')),DropdownMenuItem(value:1,child:Text('Cylindrical'))],onChanged:busy?null:(v)=>setState(()=>projection=v!)),
          if(projection>=0)...[
            SwitchListTile(title:const Text('Use calibrated lens profile'),value:calibrated,onChanged:busy?null:(v)=>setState(()=>calibrated=v)),
            if(calibrated)TextField(controller:lens,enabled:!busy,maxLines:3,decoration:const InputDecoration(labelText:'Lens profile',helperText:'width, height, fx, fy, cx, cy, k1, k2, p1, p2, k3',helperMaxLines:2))
            else TextField(controller:focal,enabled:!busy,decoration:const InputDecoration(labelText:'Focal ratio (blank = auto)')),
          ],
          if(method!=2)SwitchListTile(title:const Text('Standard inverse sRGB'),value:method==1,onChanged:busy?null:(v)=>setState(()=>method=v?1:0)),
        ],
        for(var i=0;i<groups.length;i++) ListTile(title:Text('Angle ${i+1}'),subtitle:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('${groups[i].length} photos'),for(final path in groups[i]) Text(path.split('/').last,maxLines:1,overflow:TextOverflow.ellipsis)]),trailing:IconButton(onPressed:busy?null:()=>setState(()=>groups.removeAt(i)),icon:const Icon(Icons.close))),
        if(method!=2)OutlinedButton(onPressed:busy||groups.isNotEmpty?null:analyze,child:const Text('Analyze unordered photos')),
        if(Platform.isAndroid || Platform.isIOS)...[
          FilledButton.tonalIcon(onPressed:busy || (groups.isNotEmpty && method!=2) ? null : ()=>camera(),
            icon:const Icon(Icons.camera_alt_outlined),label:const Text('Pro Camera · RAW')),
          TextButton.icon(onPressed:busy?null:()=>camera(saved:true),
            icon:const Icon(Icons.photo_library_outlined),label:const Text('Saved captures')),
        ],
        OutlinedButton(onPressed:busy?null:add,child:const Text('Import angle')),
        FilledButton(onPressed:busy||groups.isEmpty?null:create,child:const Text('Create project')),
      ],
      if(tab==1)...[
        if(root==null)const Text('Create or open a project first.'),
        if(root!=null)...[
          for(var i=0;i<stages.length;i++)ListTile(leading:Icon(i<completed?Icons.check_circle:Icons.circle_outlined),title:Text(stages[i]),trailing:i<completed?IconButton(onPressed:busy?null:()=>reset(i),icon:const Icon(Icons.restart_alt)):null),
          FilledButton(onPressed:busy||completed>=5?null:runStage,child:const Text('Run next stage')),
          if(processing)OutlinedButton(onPressed:()=>File('$root/.flutter-cancel').writeAsString('cancel'),child:const Text('Cancel processing')),
          if(completed>=5&&preview!=null&&preview.existsSync())...[
            InteractiveViewer(child:Image.file(preview,key:ValueKey('$root-$previewRevision'),cacheWidth:1600)),
            OutlinedButton(onPressed:busy?null:()=>exportFile('preview/preview.png'),child:const Text('Export preview')),
          ],
          if(completed>=4)for(final name in ['master/panorama.hdr','master/stack.png'])if(File('$root/$name').existsSync())OutlinedButton(onPressed:busy?null:()=>exportFile(name),child:Text('Export ${name.split('/').last}')),
        ],
      ],
      if(tab==2)for(final p in projects)ListTile(title:Text(p.split('/').last),onTap:busy?null:()=>open(p),trailing:IconButton(tooltip:'Delete project',onPressed:busy?null:()=>cleanup(p),icon:const Icon(Icons.delete_outline))),
    ])))));}
}
