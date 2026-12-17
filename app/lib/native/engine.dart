import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

import 'engine_bindings.dart';

/// Expected C ABI version. Must match `HDRER_CORE_ABI_VERSION` in the engine.
/// Negotiated at startup; mismatch fails with a clear diagnostic.
const int _expectedAbiVersion = HDRER_CORE_ABI_VERSION;

/// Holds the opened native library and the generated bindings wrapper.
final class _EngineHandle {
  final NativeLibrary api;
  final ffi.DynamicLibrary dylib;
  _EngineHandle(this.api, this.dylib);
}

/// Opens the native engine library and negotiates the ABI version.
///
/// On Android the library is bundled with the APK; on iOS it is linked into
/// the Runner process. Throws [StateError] if the library cannot be loaded or
/// the ABI version does not match what this Dart build expects.
_EngineHandle _openEngine() {
  final lib = Platform.isIOS
      ? ffi.DynamicLibrary.process()
      : ffi.DynamicLibrary.open('libhdrer_core.so');

  final engine = NativeLibrary(lib);
  final actual = engine.hdrer_core_abi_version();
  if (actual != _expectedAbiVersion) {
    throw StateError(
      'Engine ABI version $actual, app expects $_expectedAbiVersion. '
      'Rebuild the app or update the native engine.',
    );
  }
  return _EngineHandle(engine, lib);
}

/// Lazily-initialized engine handle. The ABI version is negotiated on first
/// access; a mismatch throws before any engine call is made.
late final _EngineHandle _engineInstance = _openEngine();
_EngineHandle get _eng => _engineInstance;

/// Cancellations are signalled by the presence of a `.flutter-cancel` file
/// inside the project root, polled by the engine's progress callback.
bool _cancelled(String root) => File('$root/.flutter-cancel').existsSync();

class Engine {
  Engine._();

  /// Checks whether the current build includes LibRaw support.
  static bool hasRaw() {
    return _eng.dylib.providesSymbol('hdrer_raw_version_v1') &&
        _eng.api.hdrer_raw_version_v1() > 0;
  }

  /// Write an exposure-adjusted preview of the project's HDR master.
  static Future<void> viewExposure(String root, String dest, double ev) =>
      Isolate.run(() => using((arena) {
        final result = _eng.api.hdrer_project_view_v1(
          root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          ev,
        );
        if (result != 0) {
          throw StateError('Exposure preview failed ($result).');
        }
      }));

  /// Generate a full-resolution RAW inspection PNG.
  static Future<void> rawPreview(String path, String dest) =>
      Isolate.run(() => using((arena) {
        final result = _eng.api.hdrer_raw_preview_v1(
          path.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        );
        if (result != 0) {
          throw StateError('Full-resolution RAW preview unavailable ($result).');
        }
      }));

  /// Export a high-bit-depth master (format 0: float EXR, 1: 16-bit TIFF).
  static Future<void> exportQuality(
    String root,
    String dest,
    int format,
    bool crop,
  ) =>
      Isolate.run(() => using((arena) {
        final result = _eng.api.hdrer_project_export_v1(
          root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          format,
          crop ? 1 : 0,
        );
        if (result != 0) {
          throw StateError(
            'High-bit-depth export failed ($result). Check storage and coverage.',
          );
        }
      }));

  /// Analyze a list of images and return grouping + duplicate info.
  static Future<Map<String, Object>> analyze(List<String> paths) =>
      Isolate.run(() => using((a) {
        final p = a<ffi.Pointer<ffi.Char>>(paths.length);
        final ids = a<ffi.Uint32>(paths.length);
        final duplicates = a<ffi.Uint32>(paths.length);
        final report = a<hdrer_analysis>();
        for (var i = 0; i < paths.length; i++) {
          p[i] = paths[i].toNativeUtf8(allocator: a).cast<ffi.Char>();
        }
        final code = _eng.api.hdrer_analyze_paths(
          p,
          paths.length,
          ids,
          duplicates,
          report,
          ffi.nullptr,
          ffi.nullptr,
        );
        if (code != 0) {
          throw StateError('Analysis failed ($code)');
        }
        final r = report.ref;
        final groups = List.generate(r.group_count, (_) => <String>[]);
        for (var i = 0; i < paths.length; i++) {
          if (ids[i] >= r.group_count) {
            throw StateError('Invalid analysis group');
          }
          if (duplicates[i] == 0xffffffff) {
            groups[ids[i]].add(paths[i]);
          }
        }
        return <String, Object>{
          'groups': groups.where((g) => g.isNotEmpty).toList(),
          'duplicates': r.duplicate_count,
          'ambiguous': r.ambiguous_pairs,
          'suggestion': r.suggestion,
        };
      }));

  /// Create a new project from grouped images.
  static Future<void> create(
    String root,
    List<List<String>> groups,
    int method,
    int projection,
    double focal,
    int stack, {
    List<double>? profile,
  }) =>
      Isolate.run(() {
        final paths = groups.expand((g) => g).toList();
        using((arena) {
          final r = root.toNativeUtf8(allocator: arena).cast<ffi.Char>();
          final p = arena<ffi.Pointer<ffi.Char>>(paths.length);
          final sizes = arena<ffi.Uint32>(groups.length);
          for (var i = 0; i < paths.length; i++) {
            p[i] = paths[i].toNativeUtf8(allocator: arena).cast<ffi.Char>();
          }
          for (var i = 0; i < groups.length; i++) {
            sizes[i] = groups[i].length;
          }
          final int code;
          if (stack >= 0) {
            code = _eng.api.hdrer_project_create_stack(
              r,
              p,
              paths.length,
              method == 2 ? stack + 10 : stack,
            );
          } else if (projection >= 0 && profile != null) {
            final cameras = arena<hdrer_rotation_camera>(groups.length);
            final distortion = arena<hdrer_lens_distortion>(groups.length);
            for (var i = 0; i < groups.length; i++) {
              final k = cameras[i];
              k.width = profile[0].toInt();
              k.height = profile[1].toInt();
              k.fx = profile[2];
              k.fy = profile[3];
              k.cx = profile[4];
              k.cy = profile[5];
              final d = distortion[i];
              d.k1 = profile[6];
              d.k2 = profile[7];
              d.p1 = profile[8];
              d.p2 = profile[9];
              d.k3 = profile[10];
            }
            code = _eng.api.hdrer_project_create_calibrated(
              r,
              p,
              paths.length,
              sizes,
              groups.length,
              method,
              projection,
              cameras,
              distortion,
            );
          } else if (projection >= 0) {
            code = _eng.api.hdrer_project_create_rotational(
              r,
              p,
              paths.length,
              sizes,
              groups.length,
              method,
              projection,
              focal,
            );
          } else {
            code = _eng.api.hdrer_project_create_grouped(
              r,
              p,
              paths.length,
              sizes,
              groups.length,
              method,
            );
          }
          if (code != 0 && (method == 2 || method == 4 || method == 6)) {
            throw StateError(
              'RAW import failed. Check camera model, compression and sensor '
              'type. Use one RAW format with matching camera, ISO and aperture. '
              'Check shutter times for the selected workflow.',
            );
          }
          if (code != 0) {
            throw StateError(
              'Project rejected (native status $code). Check photo metadata '
              'and grouping.',
            );
          }
        });
      });

  /// Number of completed stages (0..5) for a project.
  static Future<int> completed(String root) => Isolate.run(() => using((arena) {
        final out = arena<ffi.Uint32>();
        final code = _eng.api.hdrer_project_completed(
          root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          out,
        );
        if (code != 0) {
          throw StateError('Cannot read project ($code)');
        }
        return out.value;
      }));

  /// Invalidate a stage and all later generated artifacts.
  static Future<void> reset(String root, int stage) => Isolate.run(() => using((arena) {
        final code = _eng.api.hdrer_project_reset(
          root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          stage,
        );
        if (code != 0) {
          throw StateError('Reset failed ($code)');
        }
      }));

  /// Run a single project stage with progress reporting and cancellation.
  static Future<void> run(
    String root,
    int stage,
    void Function(double) onProgress,
  ) async {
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
        final callback =
            ffi.NativeCallable<hdrer_project_progressFunction>.isolateLocal(
          (ffi.Pointer<ffi.Void> context, int done, int total) {
            send.send(total == 0 ? 0.0 : done / total);
            return _cancelled(root) ? 1 : 0;
          },
          exceptionalReturn: 1,
        );
        try {
          using((arena) {
            final code = _eng.api.hdrer_project_run(
              root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
              stage,
              callback.nativeFunction,
              ffi.nullptr,
            );
            if (code != 0) {
              if (_cancelled(root)) {
                throw StateError('Cancelled.');
              }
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
