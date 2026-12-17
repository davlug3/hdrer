import 'dart:typed_data';
import 'dart:math' as math;

/// Analysis of sampled 8-bit display-referred preview RGB, not RAW or scene radiance.
/// All thresholds are code values. Rec.709 luma coefficients are an approximation
/// for SDR preview RGB; neither HDR exposure nor sensor clipping is inferred.
class PreviewSignal {
  static const bins = 64;
  final int width, height;
  final Uint8List rgb;
  final List<Int32List> histogram, waveform;
  final Int32List vectorscope;
  final Uint8List luma, edge;
  final int highlightPixels, shadowPixels;
  final double meanLuma;
  PreviewSignal._(this.width, this.height, this.rgb, this.histogram,
    this.waveform, this.vectorscope, this.luma, this.edge,
    this.highlightPixels, this.shadowPixels, this.meanLuma);

  static double y(int r, int g, int b) => .2126*r + .7152*g + .0722*b;

  factory PreviewSignal.fromMap(Map<Object?, Object?> data) {
    final w = data['width'], h = data['height'], bytes = data['rgb'];
    if (w is! int || h is! int || bytes is! Uint8List || data['signal'] != 'preview-rgb8') {
      throw const FormatException('Unsupported preview signal.');
    }
    return PreviewSignal.analyze(w,h,bytes);
  }

  factory PreviewSignal.analyze(int width, int height, Uint8List rgb) {
    if (width < 1 || height < 1 || width > 160 || height > 160 ||
        width*height > 160*160 || rgb.length != width*height*3) {
      throw const FormatException('Invalid preview frame dimensions.');
    }
    final hist = List.generate(4, (_) => Int32List(bins));
    final wave = List.generate(4, (_) => Int32List(bins*bins));
    final vectors = Int32List(bins*bins);
    final luma = Uint8List(width*height);
    final edge = Uint8List(width*height);
    var highlights = 0, shadows = 0;
    double sum = 0;
    for (var i=0; i<luma.length; i++) {
      final r=rgb[i*3], g=rgb[i*3+1], b=rgb[i*3+2];
      final v=y(r,g,b);
      luma[i]=v.round();
      sum+=v;
      final x=(i%width)*bins~/width;
      final values=[r,g,b,v.round()];
      for (var c=0;c<4;c++) {
        final level=values[c]*bins~/256;
        hist[c][level]++;
        wave[c][level*bins+x]++;
      }
      // Digital Cb/Cr, normalized around neutral chroma; display proof only.
      final cb=((b-v)/1.8556/255 + .5)*(bins-1);
      final cr=((r-v)/1.5748/255 + .5)*(bins-1);
      vectors[cr.round().clamp(0,bins-1).toInt()*bins+cb.round().clamp(0,bins-1).toInt()]++;
      if (math.max(r,math.max(g,b))>=250) highlights++;
      if (math.max(r,math.max(g,b))<=5) shadows++;
    }
    for (var row=1;row<height-1;row++) {
      for (var col=1;col<width-1;col++) {
        final i=row*width+col;
        final gx=(luma[i+1]-luma[i-1])*2 + luma[i-width+1]-luma[i-width-1]+luma[i+width+1]-luma[i+width-1];
        final gy=(luma[i+width]-luma[i-width])*2 + luma[i+width+1]-luma[i-width+1]+luma[i+width-1]-luma[i-width-1];
        edge[i]=((gx.abs()+gy.abs())/8).round().clamp(0,255).toInt();
      }
    }
    return PreviewSignal._(width,height,rgb,hist,wave,vectors,luma,edge,
      highlights,shadows,sum/luma.length);
  }

  bool zebra(int pixel, int threshold) => luma[pixel] >= threshold;
  double get highlightPercent => 100*highlightPixels/luma.length;
  double get shadowPercent => 100*shadowPixels/luma.length;
  double get meanPercent => meanLuma/255*100;
}
