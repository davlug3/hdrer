import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

typedef _Progress = ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Uint32, ffi.Uint32);
typedef _Run = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint32, ffi.Pointer<ffi.NativeFunction<_Progress>>, ffi.Pointer<ffi.Void>);
typedef _Create = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, ffi.Size, ffi.Pointer<ffi.Uint32>, ffi.Size, ffi.Int32);
typedef _Rot = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, ffi.Size, ffi.Pointer<ffi.Uint32>, ffi.Size, ffi.Int32, ffi.Int32, ffi.Double);
typedef _Stack = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, ffi.Size, ffi.Int32);
typedef _Completed = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint32>);
typedef _Reset = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint32);

final class Camera extends ffi.Struct {
  @ffi.Uint32() external int width;
  @ffi.Uint32() external int height;
  @ffi.Double() external double fx;
  @ffi.Double() external double fy;
  @ffi.Double() external double cx;
  @ffi.Double() external double cy;
  @ffi.Array(9) external ffi.Array<ffi.Double> rotation;
}
final class Distortion extends ffi.Struct {
  @ffi.Double() external double k1;
  @ffi.Double() external double k2;
  @ffi.Double() external double p1;
  @ffi.Double() external double p2;
  @ffi.Double() external double k3;
}
final class Analysis extends ffi.Struct {
  @ffi.Uint32() external int groupCount;
  @ffi.Uint32() external int duplicateCount;
  @ffi.Uint32() external int ambiguousPairs;
  @ffi.Int32() external int suggestion;
}
typedef _Cal = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, ffi.Size, ffi.Pointer<ffi.Uint32>, ffi.Size, ffi.Int32, ffi.Int32, ffi.Pointer<Camera>, ffi.Pointer<Distortion>);
typedef _Analyze = ffi.Int32 Function(ffi.Pointer<ffi.Pointer<Utf8>>, ffi.Size, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Uint32>, ffi.Pointer<Analysis>, ffi.Pointer<ffi.NativeFunction<_Progress>>, ffi.Pointer<ffi.Void>);

class Engine {
  static Future<void> viewExposure(String root, String dest, double ev) =>
    Isolate.run(() => using((arena) {
      final result = open().lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Float),
        int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, double)>('hdrer_project_view_v1')(
          root.toNativeUtf8(allocator: arena), dest.toNativeUtf8(allocator: arena), ev);
      if (result != 0) throw StateError('Exposure preview failed ($result).');
    }));

  static Future<void> rawPreview(String path, String dest) => Isolate.run(() => using((arena) {
    final result = open().lookupFunction<
      ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>),
      int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)>('hdrer_raw_preview_v1')(
      path.toNativeUtf8(allocator: arena), dest.toNativeUtf8(allocator: arena));
    if (result != 0) throw StateError('Full-resolution RAW preview unavailable ($result).');
  }));

  static Future<void> exportQuality(String root, String dest, int format, bool crop) =>
    Isolate.run(() => using((arena) {
      final result = open().lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Int32, ffi.Int32),
        int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int, int)>('hdrer_project_export_v1')(
        root.toNativeUtf8(allocator: arena), dest.toNativeUtf8(allocator: arena), format, crop ? 1 : 0);
      if (result != 0) throw StateError('High-bit-depth export failed ($result). Check storage and coverage.');
    }));

  static bool hasRaw() {
    final lib = open();
    return lib.providesSymbol('hdrer_raw_version_v1') &&
        lib.lookupFunction<ffi.Int32 Function(),int Function()>('hdrer_raw_version_v1')() > 0;
  }

  static Future<Map<String, Object>> analyze(List<String> paths) => Isolate.run(() => using((a) {
    final p = a<ffi.Pointer<Utf8>>(paths.length);
    final ids = a<ffi.Uint32>(paths.length);
    final duplicates = a<ffi.Uint32>(paths.length);
    final report = a<Analysis>();
    for (var i=0;i<paths.length;i++) { p[i]=paths[i].toNativeUtf8(allocator:a); }
    final code = open().lookupFunction<_Analyze,int Function(ffi.Pointer<ffi.Pointer<Utf8>>,int,ffi.Pointer<ffi.Uint32>,ffi.Pointer<ffi.Uint32>,ffi.Pointer<Analysis>,ffi.Pointer<ffi.NativeFunction<_Progress>>,ffi.Pointer<ffi.Void>)>('hdrer_analyze_paths')(p,paths.length,ids,duplicates,report,ffi.nullptr,ffi.nullptr);
    if(code!=0) throw StateError('Analysis failed ($code)');
    final groups = List.generate(report.ref.groupCount, (_) => <String>[]);
    for(var i=0;i<paths.length;i++){
      if(ids[i]>=groups.length) throw StateError('Invalid analysis group');
      if(duplicates[i]==0xffffffff) groups[ids[i]].add(paths[i]);
    }
    return <String,Object>{'groups':groups.where((g)=>g.isNotEmpty).toList(),'duplicates':report.ref.duplicateCount,'ambiguous':report.ref.ambiguousPairs,'suggestion':report.ref.suggestion};
  }));

  static ffi.DynamicLibrary open() => Platform.isIOS
      ? ffi.DynamicLibrary.process()
      : ffi.DynamicLibrary.open('libhdrer_core.so');

  static Future<void> create(String root, List<List<String>> groups,
      int method, int projection, double focal, int stack, {List<double>? profile}) =>
      Isolate.run(() {
        final lib = open();
        final paths = groups.expand((g) => g).toList();
        using((arena) {
          final r = root.toNativeUtf8(allocator: arena);
          final p = arena<ffi.Pointer<Utf8>>(paths.length);
          final sizes = arena<ffi.Uint32>(groups.length);
          for (var i = 0; i < paths.length; i++) {
            p[i] = paths[i].toNativeUtf8(allocator: arena);
          }
          for (var i = 0; i < groups.length; i++) {
            sizes[i] = groups[i].length;
          }
          final int code;
          if (stack >= 0) {
            code = lib.lookupFunction<_Stack, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, int)>('hdrer_project_create_stack')(r,p,paths.length,method==2 ? stack+10 : stack);
          } else if (projection >= 0 && profile != null) {
            final cameras=arena<Camera>(groups.length);
            final distortion=arena<Distortion>(groups.length);
            for(var i=0;i<groups.length;i++){
              final k=cameras[i];
              k.width=profile[0].toInt(); k.height=profile[1].toInt();
              k.fx=profile[2]; k.fy=profile[3]; k.cx=profile[4]; k.cy=profile[5];
              final d=distortion[i];
              d.k1=profile[6]; d.k2=profile[7]; d.p1=profile[8]; d.p2=profile[9]; d.k3=profile[10];
            }
            code=lib.lookupFunction<_Cal,int Function(ffi.Pointer<Utf8>,ffi.Pointer<ffi.Pointer<Utf8>>,int,ffi.Pointer<ffi.Uint32>,int,int,int,ffi.Pointer<Camera>,ffi.Pointer<Distortion>)>('hdrer_project_create_calibrated')(r,p,paths.length,sizes,groups.length,method,projection,cameras,distortion);
          } else if (projection >= 0) {
            code = lib.lookupFunction<_Rot, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, ffi.Pointer<ffi.Uint32>, int,int,int,double)>('hdrer_project_create_rotational')(r,p,paths.length,sizes,groups.length,method,projection,focal);
          } else {
            code = lib.lookupFunction<_Create, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, ffi.Pointer<ffi.Uint32>, int,int)>('hdrer_project_create_grouped')(r,p,paths.length,sizes,groups.length,method);
          }
          if (code != 0 && (method==2 || method==4 || method==6)) {
            throw StateError('RAW import failed. Check camera model, compression and sensor type. Use one RAW format with matching camera, ISO and aperture. Check shutter times for the selected workflow.');
          }
          if (code != 0) throw StateError('Project rejected (native status $code). Check photo metadata and grouping.');
        });
      });

  static Future<int> completed(String root) => Isolate.run(() => using((arena) {
    final out = arena<ffi.Uint32>();
    final code = open().lookupFunction<_Completed,int Function(ffi.Pointer<Utf8>,ffi.Pointer<ffi.Uint32>)>('hdrer_project_completed')(root.toNativeUtf8(allocator:arena),out);
    if (code != 0) throw StateError('Cannot read project ($code)');
    return out.value;
  }));

  static Future<void> reset(String root,int stage) => Isolate.run(() => using((arena) {
    final code = open().lookupFunction<_Reset,int Function(ffi.Pointer<Utf8>,int)>('hdrer_project_reset')(root.toNativeUtf8(allocator:arena),stage);
    if (code != 0) throw StateError('Reset failed ($code)');
  }));

  static Future<void> run(String root,int stage,void Function(double) onProgress) async {
    final port = ReceivePort();
    final sub = port.listen((message) {
      if (message is double) onProgress(message);
    });
    final send = port.sendPort;
    try {
      await _runStage(root, stage, send);
    } finally {
      await sub.cancel();
      port.close();
    }
  }

  // Keep the worker closure in a separate scope: the UI callback and
  // ReceivePort must never be captured by the isolate.
  static Future<void> _runStage(String root, int stage, SendPort send) =>
      Isolate.run(() {
        final callback = ffi.NativeCallable<_Progress>.isolateLocal((ffi.Pointer<ffi.Void> context, int done, int total) {
          send.send(total == 0 ? 0.0 : done / total);
          return File('$root/.flutter-cancel').existsSync() ? 1 : 0;
        }, exceptionalReturn: 1);
        try {
          using((arena) {
            final code = open().lookupFunction<_Run,int Function(ffi.Pointer<Utf8>,int,ffi.Pointer<ffi.NativeFunction<_Progress>>,ffi.Pointer<ffi.Void>)>('hdrer_project_run')(root.toNativeUtf8(allocator:arena),stage,callback.nativeFunction,ffi.nullptr);
            if (code != 0) {
              if (File('$root/.flutter-cancel').existsSync()) throw StateError('Cancelled.');
              final hint = switch (stage) {
                0 => 'Registration failed. Check image dimensions, sharpness and overlap.',
                1 => 'Calibration failed. Check exposure metadata and camera response.',
                2 => 'Merge or stitch failed. Check overlap, moving subjects and lens settings.',
                3 => 'Master write failed. Check available storage.',
                _ => 'Preview generation failed. Check storage and output dimensions.',
              };
              throw StateError('$hint (native status $code)');
            }
          });
        } finally {
          callback.close();
        }
      });

}
