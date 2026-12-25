part of 'develop_dialog.dart';

const _kinds = ['Radial', 'Linear', 'Luminance', 'Color range', 'Brush'];

extension _LocalTools on _DevelopDialogState {
  List<double> get line {
    final g = draft.grade;
    if (g.lines[curve].isEmpty && List.generate(5, (i) => i).every((i) => g.values[18+curve*5+i]==i/4)) {
      return [0,0,1,1];
    }
    return g.line(curve);
  }

  void replaceCurve(List<double> points) {
    change(draft.copyWith(grade: draft.grade.withLine(curve, points)));
  }

  void moveKnot(double x, double y) {
    final p = [...line];
    final j = knot*2;
    if (j>0 && j<p.length-2) {
      p[j] = x.clamp(p[j-2]+.001, p[j+2]-.001).toDouble();
    }
    p[j+1] = y;
    replaceCurve(p);
  }

  List<Widget> curvesPanel() {
    final p = line;
    knot = knot.clamp(0,p.length~/2-1).toInt();
    final j = 2*knot;
    final color = [Theme.of(context).colorScheme.primary, Colors.redAccent, Colors.green, Colors.blueAccent][curve];
    return [
      choices(_DevelopDialogState.channels, curve, (i) { curve=i; knot=0; }),
      Wrap(spacing: 4, children: [
        for (final entry in const <String,List<double>>{
          'Linear': [], 'Contrast': [0,0,.25,.17,.5,.5,.75,.83,1,1],
          'Matte': [0,.09,.32,.32,.75,.8,1,.95],
          'Lift shadows': [0,0,.2,.34,.6,.65,1,1],
        }.entries) TextButton(onPressed: () { checkpoint(); knot=0; replaceCurve(entry.value); },
          child: Text(entry.key)),
      ]),
      LayoutBuilder(builder: (context, box) {
        final size = Size(box.maxWidth, math.min(238.0,box.maxWidth*.68));
        Offset normalized(Offset q) => Offset((q.dx/size.width).clamp(0.0,1.0).toDouble(),
          (1-q.dy/size.height).clamp(0.0,1.0).toDouble());
        void select(Offset q) {
          final a=normalized(q);
          var nearest=0, distance=double.infinity;
          for (int i=0;i<p.length;i+=2) {
            final d=Offset((p[i]-a.dx)*size.width,(p[i+1]-a.dy)*size.height).distance;
            if(d<distance){nearest=i;distance=d;}
          }
          if (distance<22 || p.length>=32) { redraw(() => knot=nearest~/2); return; }
          var i=0;
          while(i<p.length-2 && p[i]<a.dx){i+=2;}
          if(i==0 || a.dx-p[i-2]<.004 || p[i]-a.dx<.004) {
            redraw(() => knot=(i>0 && a.dx-p[i-2]<.004 ? i-2 : i)~/2);
            return;
          }
          knot=i~/2;
          replaceCurve([...p]..insertAll(i,[a.dx,a.dy]));
        }
        return GestureDetector(behavior: HitTestBehavior.opaque,
          onTapUp: (d) {checkpoint();select(d.localPosition);},
          onPanStart: (d) {checkpoint();select(d.localPosition);},
          onPanUpdate: (d) {final a=normalized(d.localPosition);moveKnot(a.dx,a.dy);},
          child: CustomPaint(size:size,painter:_SplinePainter(p,knot,color,draft.grade.lines[curve].isNotEmpty)));
      }),
      Row(children: [
        IconButton(tooltip:'Previous point',onPressed:knot==0?null:()=>redraw(()=>knot--),icon:const Icon(Icons.chevron_left)),
        Text('Point ${knot+1} / ${p.length~/2}'),
        IconButton(tooltip:'Next point',onPressed:j==p.length-2?null:()=>redraw(()=>knot++),icon:const Icon(Icons.chevron_right)),
        const Spacer(),
        IconButton(tooltip:'Remove point',onPressed:j==0||j==p.length-2?null:(){
          checkpoint(); knot--; replaceCurve([...p]..removeRange(j,j+2));
        },icon:const Icon(Icons.remove_circle_outline)),
      ]),
      const Text('Tap the graph to add a point. Drag a point or type its coordinates.'),
      if (j>0 && j<p.length-2) slider('Input',p[j],(x)=>moveKnot(x,p[j+1]),
        floor:p[j-2]+.001,ceiling:p[j+2]-.001,min:0,reset:(p[j-2]+p[j+2])/2,factor:255,index:j),
      slider('Output',p[j+1],(y)=>moveKnot(p[j],y),min:0,floor:-4,ceiling:5,reset:p[j],factor:255,index:j+1),
    ];
  }

  List<List<double>> get layers => draft.grade.layers;
  void putLayers(List<List<double>> values) {
    layer=values.isEmpty?0:layer.clamp(0,values.length-1).toInt();
    change(draft.copyWith(grade:draft.grade.withLayers(values)));
  }
  void putLayer(List<double> a) => putLayers([...layers]..[layer]=List<double>.unmodifiable(a));

  void drawAt(Offset pos, Size size, {bool start=false}) {
    if(layers.isEmpty)return;
    final a=[...layers[layer]];
    double x=(pos.dx/size.width).clamp(0.0,1.0).toDouble();
    double y=(pos.dy/size.height).clamp(0.0,1.0).toDouble();
    if(a[0]==4) {
      final r=a[5]*(erase ? -1 : 1);
      final from=start||a.length==17?Offset(x,y):Offset(a[a.length-3],a[a.length-2]);
      final delta=Offset(x,y)-from;
      final steps=math.max(1,(delta.distance/(r.abs()*.4)).ceil());
      for(int i=1;i<=steps && a.length<17+2048*3;i++){
        final q=from+delta*(i/steps);
        a.addAll([q.dx.clamp(0.0,1.0).toDouble(),q.dy.clamp(0.0,1.0).toDouble(),r]);
      }
    } else { a[3]=x; a[4]=y; }
    putLayer(a);
  }

  Widget imageCanvas() {
    final bytes=image!;
    final data=ByteData.sublistView(bytes);
    final aspect=data.getUint32(16)/data.getUint32(20);
    final active=panel==10 && !before && layers.isNotEmpty && editingMask &&
        [0,1,4].contains(layers[layer][0].toInt());
    return InteractiveViewer(transformationController:zoom,maxScale:12,
      panEnabled:!active,scaleEnabled:!active,
      child: Center(child:AspectRatio(aspectRatio:aspect,child:LayoutBuilder(builder:(context,box) {
        final photo=Image.memory(bytes,fit:BoxFit.contain,gaplessPlayback:true);
        if(!active)return photo;
        final a=layers[layer];
        void begin(Offset p){ checkpoint();drawAt(p,box.biggest,start:true); }
        return GestureDetector(behavior:HitTestBehavior.opaque,
          onTapUp:(d)=>begin(d.localPosition),onPanStart:(d)=>begin(d.localPosition),
          onPanUpdate:(d)=>drawAt(d.localPosition,box.biggest),
          child:CustomPaint(foregroundPainter:_MaskGuide(a),child:photo));
      }))));
  }

  List<Widget> maskPanel() {
    final current=layers.isEmpty?null:layers[layer];
    final a=current;
    final kind=a?[0].toInt();
    Widget control(int i,String label,{double? min,double? max,double reset=0,double factor=100,String unit=''}) {
      final lo=math.max(Grade.layerMin[i],i==16?a![15]:i==5 && kind==4 ? .002:Grade.layerMin[i]);
      final hi=math.min(Grade.layerMax[i],i==15?a![16]:i==5 && kind==4 ? .25:Grade.layerMax[i]);
      return slider(label,a![i],(v)=>putLayer([...layers[layer]]..[i]=v),index:100+layer*20+i,
        min:min??lo,max:max??hi,floor:lo,ceiling:hi,reset:reset,factor:factor,unit:unit);
    }
    return [
      Row(children:[
        Expanded(child:DropdownButton<int>(value:layers.isEmpty?null:layer,isExpanded:true,
          hint:const Text('No masks yet'),items:[
            for(int i=0;i<layers.length;i++)DropdownMenuItem(value:i,
              child:Text('${i+1} · ${_kinds[layers[i][0].toInt()]}${layers[i][1]==0?" · Off":""}')),
          ],onChanged:(i){if(i!=null){redraw((){layer=i;erase=false;});schedule();}})),
        PopupMenuButton<int>(enabled:layers.length<12,tooltip:'Add mask',icon:const Icon(Icons.add_circle_outline),
          itemBuilder:(_)=>[for(int i=0;i<_kinds.length;i++) PopupMenuItem(value:i,child:Text(_kinds[i]))],
          onSelected:(i){
            checkpoint();layer=layers.length;overlay=true;editingMask=true;erase=false;
            putLayers([...layers,<double>[i.toDouble(),1,0,i==3?0:.5,.5,i==4 ? .04:i==3 ? .09:.3,.3,0,.5,1,0,0,0,0,0,i==2 ? .5:0,1]]);
          }),
        if(a!=null) ...[
          IconButton(tooltip:'Duplicate mask',onPressed:layers.length>=12?null:(){checkpoint();layer=layers.length;putLayers([...layers,a]);},icon:const Icon(Icons.copy)),
          IconButton(tooltip:'Delete mask',onPressed:(){checkpoint();putLayers([...layers]..removeAt(layer));},icon:const Icon(Icons.delete_outline)),
        ],
      ]),
      if(a==null)const Text('Use + to create a radial, linear, luminance, color or brush mask. Each mask has its own light and color controls.'),
      if(a!=null)...[
        Wrap(spacing:5,children:[
          for(final i in [1,2])FilterChip(label:Text(i==1?'Enabled':'Invert'),selected:a[i]==1,
            onSelected:(v){checkpoint();putLayer([...a]..[i]=v?1:0);}),
          FilterChip(label:const Text('Overlay'),selected:overlay,onSelected:(v){redraw(()=>overlay=v);schedule();}),
          if([0,1,4].contains(kind))FilterChip(label:Text(kind==4?'Paint':'Position'),selected:editingMask,
            onSelected:(v)=>redraw(()=>editingMask=v)),
          if(kind==4)...[
            FilterChip(label:const Text('Eraser'),selected:erase,onSelected:(v)=>redraw(()=>erase=v)),
            TextButton(onPressed:(){checkpoint();putLayer(a.take(17).toList());},child:const Text('Clear brush')),
          ],
        ]),
        if(kind==4) Text(a.length>=6161?'Brush full. Add another mask.':'Paint on the photo. Turn off Paint to zoom or pan.'),
        if(kind==0||kind==1) const Text('Drag on the photo to position. Turn off Position to zoom or pan.'),
        control(9,'Opacity',reset:1,unit:'%'),
        control(8,'Feather',reset:.5,unit:'%'),
        if(kind==4)control(5,'Brush size',reset:.04,unit:'%'),
        if(kind==3)...[control(3,'Hue',factor:360,unit:'°'),control(5,'Hue tolerance',max:.5,reset:.09,factor:360,unit:'°')],
        if(kind==0||kind==1)...[
          control(5,kind==0?'Horizontal radius':'Falloff distance',max:1,reset:.3,unit:'%'),
          if(kind==0)control(6,'Vertical radius',max:1,reset:.3,unit:'%'),
          control(7,'Angle',min:-180,max:180,factor:1,unit:'°'),
          control(3,'Center X',reset:.5,unit:'%'),control(4,'Center Y',reset:.5,unit:'%'),
        ],
        control(15,'Luminance low',factor:255),control(16,'Luminance high',factor:255,reset:1),
        const Divider(),
        control(10,'Local exposure',min:-4,max:4,factor:1,unit:' EV'),
        for(final e in {11:'Local contrast',12:'Local warmth',13:'Local tint',14:'Local saturation'}.entries)
          control(e.key,e.value,min:-1,max:1),
      ],
    ];
  }
}

class _MaskGuide extends CustomPainter {
  _MaskGuide(this.a);
  final List<double> a;
  @override void paint(Canvas c,Size s) {
    final paint=Paint()..color=Colors.white70..strokeWidth=1.3..style=PaintingStyle.stroke;
    c.clipRect(Offset.zero & s);
    if(a[0]==4) {
      if(a.length>17)c.drawOval(Rect.fromCenter(center:Offset(a[a.length-3]*s.width,a[a.length-2]*s.height),
        width:2*a.last.abs()*s.width,height:2*a.last.abs()*s.height),paint);
      return;
    }
    c.translate(a[3]*s.width,a[4]*s.height);
    c.drawCircle(Offset.zero,5,paint);
    final path=Path();
    final angle=a[7]*math.pi/180,co=math.cos(angle),si=math.sin(angle);
    for(int i=0;i<=100;i++) {
      final u=a[0]==0?a[5]*math.cos(i*math.pi/50):0.0;
      final v=a[0]==0?a[6]*math.sin(i*math.pi/50):i/25-2;
      final x=(u*co-v*si)*s.width,y=(u*si+v*co)*s.height;
      if(i==0){path.moveTo(x,y);}else{path.lineTo(x,y);}
    }
    c.drawPath(path,paint);
  }
  @override bool shouldRepaint(_MaskGuide old)=>a!=old.a;
}

class _SplinePainter extends CustomPainter {
  _SplinePainter(this.p,this.selected,this.color,this.smooth);
  final List<double> p;
  final int selected;
  final Color color;
  final bool smooth;
  @override void paint(Canvas c,Size s) {
    final pen=Paint()..color=const Color(0xff283240);
    c.drawRect(Offset.zero & s,pen);
    pen.color=Colors.white24;
    for(int i=0;i<=4;i++){
      c.drawLine(Offset(i*s.width/4,0),Offset(i*s.width/4,s.height),pen);
      c.drawLine(Offset(0,i*s.height/4),Offset(s.width,i*s.height/4),pen);
    }
    c.drawLine(Offset(0,s.height),Offset(s.width,0),pen);
    double slope(int i)=>(p[i+3]-p[i+1])/(p[i+2]-p[i]);
    double tangent(int i){
      final a=slope(i==0?0:i-2),b=slope(i==p.length-2?i-2:i);
      return a*b>0?2*a*b/(a+b):0;
    }
    final path=Path()..moveTo(0,s.height*(1-p[1]));
    for(int i=0;i<p.length-2;i+=2){
      final dx=(p[i+2]-p[i])/3;
      if(smooth){
        path.cubicTo((p[i]+dx)*s.width,(1-p[i+1]-dx*tangent(i))*s.height,
          (p[i+2]-dx)*s.width,(1-p[i+3]+dx*tangent(i+2))*s.height,
          p[i+2]*s.width,(1-p[i+3])*s.height);
      }else{path.lineTo(p[i+2]*s.width,(1-p[i+3])*s.height);}
    }
    c.save();c.clipRect(Offset.zero & s);
    pen..color=color..style=PaintingStyle.stroke..strokeWidth=2;
    c.drawPath(path,pen);c.restore();
    pen.style=PaintingStyle.fill;
    for(int i=0;i<p.length;i+=2){
      final center=Offset(p[i]*s.width,(1-p[i+1].clamp(0.0,1.0).toDouble())*s.height);
      pen.color=Colors.black;c.drawCircle(center,8,pen);
      pen.color=i==selected*2?Colors.white:color;c.drawCircle(center,i==selected*2?6:4,pen);
    }
  }
  @override bool shouldRepaint(_SplinePainter old)=>true;
}
