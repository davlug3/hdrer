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

class Engine {
  static ffi.DynamicLibrary open() => Platform.isIOS
      ? ffi.DynamicLibrary.process()
      : ffi.DynamicLibrary.open('libhdrer_core.so');

  static Future<void> create(String root, List<List<String>> groups,
      int method, int projection, double focal, int stack) =>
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
            code = lib.lookupFunction<_Stack, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, int)>('hdrer_project_create_stack')(r,p,paths.length,stack);
          } else if (projection >= 0) {
            code = lib.lookupFunction<_Rot, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, ffi.Pointer<ffi.Uint32>, int,int,int,double)>('hdrer_project_create_rotational')(r,p,paths.length,sizes,groups.length,method,projection,focal);
          } else {
            code = lib.lookupFunction<_Create, int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Pointer<Utf8>>, int, ffi.Pointer<ffi.Uint32>, int,int)>('hdrer_project_create_grouped')(r,p,paths.length,sizes,groups.length,method);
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
      await Isolate.run(() {
        final callback = ffi.NativeCallable<_Progress>.isolateLocal((context,done,total) {
          send.send(total == 0 ? 0.0 : done / total);
          return File('$root/.flutter-cancel').existsSync() ? 1 : 0;
        }, exceptionalReturn: 1);
        try {
          using((arena) {
            final code = open().lookupFunction<_Run,int Function(ffi.Pointer<Utf8>,int,ffi.Pointer<ffi.NativeFunction<_Progress>>,ffi.Pointer<ffi.Void>)>('hdrer_project_run')(root.toNativeUtf8(allocator:arena),stage,callback.nativeFunction,ffi.nullptr);
            if (code != 0) throw StateError('Stage stopped (native status $code)');
          });
        } finally {
          callback.close();
        }
      });
    } finally {
      await sub.cancel();
      port.close();
    }
  }
}
