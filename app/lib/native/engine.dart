import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

import 'engine_bindings.dart';
import 'native_progress.dart';
import '../display_settings.dart';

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
final _EngineHandle _engineInstance = _openEngine();
_EngineHandle get _eng => _engineInstance;

/// Cancellations are signalled by the presence of a `.flutter-cancel` file
/// inside the project root, polled by the engine's progress callback, and
/// (when the native token ABI is present) by an atomic cancel token checked
/// at the same engine checkpoints. The file remains as a fallback for older
/// native libraries and for the pre-run cleanup paths.
bool _cancelled(String root) => File('$root/.flutter-cancel').existsSync();

typedef _TokenCreateNative = ffi.NativeFunction<ffi.Pointer<ffi.Void> Function()>;
typedef _TokenCreateDart = ffi.Pointer<ffi.Void> Function();
typedef _TokenCancelNative =
    ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>;
typedef _TokenCancelDart = void Function(ffi.Pointer<ffi.Void>);
typedef _TokenDestroyNative =
    ffi.NativeFunction<ffi.Void Function(ffi.Pointer<ffi.Void>)>;
typedef _TokenDestroyDart = void Function(ffi.Pointer<ffi.Void>);
typedef _ProjectRunV2Native = ffi.NativeFunction<
    ffi.Int32 Function(
      ffi.Pointer<ffi.Char>,
      ffi.Uint32,
      ffi.Pointer<ffi.NativeFunction<hdrer_project_progressFunction>>,
      ffi.Pointer<ffi.Void>,
      ffi.Pointer<ffi.Void>,
    )>;
typedef _ProjectRunV2Dart = int Function(
  ffi.Pointer<ffi.Char>,
  int,
  ffi.Pointer<ffi.NativeFunction<hdrer_project_progressFunction>>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
);

/// Live cancel tokens by project root (native addresses). Created on the UI
/// isolate, passed by address to the worker isolate, destroyed after the run.
final Map<String, int> _cancelTokenAddresses = {};

bool _tokenApiAvailable() =>
    _eng.dylib.providesSymbol('hdrer_cancel_token_create') &&
    _eng.dylib.providesSymbol('hdrer_project_run_v2');

int _createCancelToken(String root) {
  if (!_tokenApiAvailable()) return 0;
  final create = _eng.dylib.lookupFunction<_TokenCreateNative, _TokenCreateDart>('hdrer_cancel_token_create')();
  final address = create.address;
  if (address != 0) _cancelTokenAddresses[root] = address;
  return address;
}

void _destroyCancelToken(String root, int address) {
  _cancelTokenAddresses.remove(root);
  if (address == 0) return;
  try {
    _eng.dylib
        .lookupFunction<_TokenDestroyNative, _TokenDestroyDart>(
            'hdrer_cancel_token_destroy')(
        ffi.Pointer<ffi.Void>.fromAddress(address));
  } catch (_) {
    // Token library slice may be absent on older builds; nothing to free.
  }
}

class Engine {
  Engine._();

  /// Checks whether the current build includes LibRaw support.
  static bool hasRaw() {
    return _eng.dylib.providesSymbol('hdrer_raw_version_v1') &&
        _eng.api.hdrer_raw_version_v1() > 0;
  }

  /// Write an exposure-adjusted preview of the project's HDR master.
  static Future<void> viewExposure(String root, String dest, double ev) =>
      Isolate.run(
        () => using((arena) {
          final result = _eng.api.hdrer_project_view_v1(
            root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
            dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
            ev,
          );
          if (result != 0) {
            throw StateError('Exposure preview failed ($result).');
          }
        }),
      );

  /// Full-resolution SDR proof from the unchanged linear merge buffer.
  static Future<DisplayStats> viewDisplay(
    String root,
    String dest,
    double ev,
    ToneOperator tone,
    int channel,
    int overlay,
    String? lut,
  ) => _viewDisplay(root, dest, ev, tone, channel, overlay, lut, 0);

  /// Bounded proof for interactive inspection. Source dimensions remain in stats.
  static Future<DisplayStats> viewDisplayProxy(
    String root, String dest, double ev, ToneOperator tone, int channel,
    int overlay, String? lut, {int maxEdge = 1536}
  ) => _viewDisplay(root, dest, ev, tone, channel, overlay, lut, maxEdge);

  static Future<DisplayStats> _viewDisplay(
    String root, String dest, double ev, ToneOperator tone, int channel,
    int overlay, String? lut, int maxEdge,
  ) => Isolate.run(
    () => using((arena) {
      final stats = arena<hdrer_view_stats>();
      final source = root.toNativeUtf8(allocator: arena).cast<ffi.Char>();
      final target = dest.toNativeUtf8(allocator: arena).cast<ffi.Char>();
      final cube = lut == null ? ffi.nullptr.cast<ffi.Char>() : lut.toNativeUtf8(allocator: arena).cast<ffi.Char>();
      final result = maxEdge == 0
        ? _eng.api.hdrer_project_view_v2(source, target, ev, tone.index, channel, overlay, cube, stats)
        : _eng.api.hdrer_project_view_v3(source, target, ev, tone.index, channel, overlay, cube, maxEdge, stats);
      if (result != 0) {
        throw StateError(
          'Display render failed ($result). Check the project and LUT format.',
        );
      }
      final s = stats.ref;
      return DisplayStats(
        s.width,
        s.height,
        s.covered,
        s.shadows,
        s.highlights,
        List.generate(256, (i) => s.histogram[i], growable: false),
      );
    }),
  );

  /// Read-only packed scene-linear texture for the live inspection shader.
  static Future<void> gpuProof(String root, String dest, {int maxEdge = 1024}) =>
      Isolate.run(() => using((arena) {
        final result = _eng.api.hdrer_project_gpu_proof_v1(
          root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
          maxEdge,
        );
        if (result != 0) throw StateError('GPU proof input unavailable ($result).');
      }));

  static Future<List<double>?> inspectPixel(String root, int x, int y) =>
      Isolate.run(
        () => using((arena) {
          final bgr = arena<ffi.Float>(3);
          final valid = arena<ffi.Uint8>();
          final result = _eng.api.hdrer_project_inspect_v1(
            root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
            x,
            y,
            bgr,
            valid,
          );
          if (result != 0) {
            throw StateError('Pixel inspection failed ($result).');
          }
          return valid.value == 0 ? null : [bgr[2], bgr[1], bgr[0]];
        }),
      );

  static Future<void> exportColor(
    String root,
    String dest,
    int format,
    bool crop,
    OutputSpace space,
    OutputTransfer transfer,
    ToneOperator tone,
    double ev,
    String? lut,
    String? icc,
  ) => Isolate.run(
    () => using((arena) {
      final result = _eng.api.hdrer_project_export_v2(
        root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        format,
        crop ? 1 : 0,
        space.index,
        transfer.index,
        tone.index,
        ev,
        lut == null
            ? ffi.nullptr
            : lut.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        icc == null
            ? ffi.nullptr
            : icc.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
      );
      if (result != 0) {
        throw StateError(
          'Color export failed ($result). Check output settings, ICC profile, LUT and storage.',
        );
      }
    }),
  );

  static Future<Map<String, String>> sourceMetadata(String root, int index) =>
      Isolate.run(
        () => using((arena) {
          final info = arena<hdrer_photo_info>();
          final result = _eng.api.hdrer_project_source_info_v1(
            root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
            index,
            info,
          );
          if (result != 0) {
            throw StateError('Source metadata unavailable ($result).');
          }
          final m = info.ref;
          String txt(ffi.Array<ffi.Char> chars) {
            final bytes = <int>[];
            for (var i = 0; i < 128 && chars[i] != 0; i++) {
              bytes.add(chars[i] & 255);
            }
            return utf8.decode(bytes, allowMalformed: true);
          }

          String known(int flag, String value) =>
              (m.present & flag) != 0 ? value : 'Unknown';
          return <String, String>{
            'Dimensions': m.width > 0 && m.height > 0
                ? '${m.width} × ${m.height}'
                : 'Unknown',
            'Shutter (s)': known(1, m.seconds.toStringAsPrecision(5)),
            'Aperture': known(2, m.f_number.toStringAsFixed(1)),
            'ISO': known(4, m.iso.toStringAsFixed(0)),
            'Make': known(8, txt(m.make)),
            'Model': known(16, txt(m.model)),
            'Lens': known(32, txt(m.lens)),
            'Focal length (mm)': known(64, m.focal_mm.toStringAsFixed(1)),
            'White balance tag': known(128, m.white_balance.toString()),
            'Color space tag': known(256, m.color_space.toString()),
            'Orientation': known(512, m.orientation.toString()),
          };
        }),
      );

  static Future<void> editor(String source, String dest, String recipe,
      int kind, int edge, int channel) => Isolate.run(() => using((arena) {
    final status = _eng.api.hdrer_editor_v1(
      source.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
      dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
      recipe.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
      kind, edge, channel);
    if (status != 0) throw StateError('Cannot render edit ($status). Check the source and available storage.');
  }));

  /// Generate a full-resolution RAW inspection PNG.
  static Future<void> rawPreview(String path, String dest) => Isolate.run(
    () => using((arena) {
      final result = _eng.api.hdrer_raw_preview_v1(
        path.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        dest.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
      );
      if (result != 0) {
        throw StateError('Full-resolution RAW preview unavailable ($result).');
      }
    }),
  );

  /// Generate a small, approximate RAW display thumbnail. The reserved
  /// destination suffix opts in to bounded output using the existing C ABI.
  static Future<void> rawThumbnail(String path, String dest) async {
    if (!dest.endsWith('.hdrer-thumb.jpg')) {
      throw ArgumentError('Thumbnail destination must end in .hdrer-thumb.jpg');
    }
    await rawPreview(path, dest);
  }

  /// Export a high-bit-depth master (format 0: float EXR, 1: 16-bit TIFF).
  static Future<void> exportQuality(
    String root,
    String dest,
    int format,
    bool crop,
  ) => Isolate.run(
    () => using((arena) {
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
    }),
  );

  /// Analyze a list of images and return grouping + duplicate info.
  static Future<Map<String, Object>> analyze(List<String> paths) => Isolate.run(
    () => using((a) {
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
        var detail = '';
        try {
          final diagnostic = _eng.dylib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('hdrer_analysis_error_v1')();
          if (diagnostic != ffi.nullptr) detail = diagnostic.toDartString();
        } catch (_) {}
        throw StateError('Analysis failed ($code). $detail');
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
    }),
  );

  /// Create a new project from grouped images.
  static Future<void> create(
    String root,
    List<List<String>> groups,
    int method,
    int projection,
    double focal,
    int stack, {
    List<double>? profile,
    bool shareInputs = false,
  }) => Isolate.run(() {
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
      ffi.Pointer<hdrer_rotation_camera> cameras = ffi.nullptr;
      ffi.Pointer<hdrer_lens_distortion> distortion = ffi.nullptr;
      if (projection >= 0 && profile != null && stack < 0) {
        cameras = arena<hdrer_rotation_camera>(groups.length);
        distortion = arena<hdrer_lens_distortion>(groups.length);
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
      }
      final int code;
      if (shareInputs) {
        final create = _eng.dylib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>,
            ffi.Size, ffi.Pointer<ffi.Uint32>, ffi.Size, ffi.Int, ffi.Int,
            ffi.Double, ffi.Int, ffi.Pointer<hdrer_rotation_camera>, ffi.Pointer<hdrer_lens_distortion>),
          int Function(ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Pointer<ffi.Char>>,
            int, ffi.Pointer<ffi.Uint32>, int, int, int,
            double, int, ffi.Pointer<hdrer_rotation_camera>, ffi.Pointer<hdrer_lens_distortion>)
        >('hdrer_project_create_shared_v1');
        code = create(r, p, paths.length, sizes, groups.length, method,
          projection, cameras == ffi.nullptr ? focal : 0.0, stack, cameras, distortion);
      } else if (stack >= 0) {
        code = _eng.api.hdrer_project_create_stack(r, p, paths.length,
          method == 2 ? stack + 10 : stack);
      } else if (cameras != ffi.nullptr) {
        code = _eng.api.hdrer_project_create_calibrated(r, p, paths.length,
          sizes, groups.length, method, projection, cameras, distortion);
      } else if (projection >= 0) {
        code = _eng.api.hdrer_project_create_rotational(r, p, paths.length,
          sizes, groups.length, method, projection, focal);
      } else {
        code = _eng.api.hdrer_project_create_grouped(r, p, paths.length,
          sizes, groups.length, method);
      }
      if (code != 0) {
        var detail = '';
        try {
          final diagnostic = _eng.dylib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('hdrer_project_create_error_v1')();
          if (diagnostic != ffi.nullptr) detail = diagnostic.toDartString();
        } catch (_) { /* Older native libraries lack this optional diagnostic. */ }
        throw StateError('Project rejected (native status $code). ${detail.isEmpty ? "Check input files, exposure metadata and grouping." : detail}');
      }
    });
  });

  /// Share only immutable inputs/committed alignment data. Native code
  /// falls back to an independent copy when hard links are unsupported.
  static Future<void> cloneImmutable(String source, String target) => Isolate.run(
    () => using((arena) {
      final clone = _eng.dylib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>),
        int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)
      >('hdrer_storage_clone_v1');
      final result = clone(source.toNativeUtf8(allocator: arena),
          target.toNativeUtf8(allocator: arena));
      if (result != 0) throw StateError('Cannot reuse alignment cache. Check available storage.');
    }),
  );

  static Future<List<int>> storageUsage(String root) => Isolate.run(
    () => using((arena) {
      final usage = _eng.dylib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint64>),
        int Function(ffi.Pointer<Utf8>, ffi.Pointer<ffi.Uint64>)
      >('hdrer_storage_usage_v1');
      final bytes = arena<ffi.Uint64>(5);
      if (usage(root.toNativeUtf8(allocator: arena), bytes) != 0) {
        throw StateError('Storage usage unavailable.');
      }
      return List.generate(5, (i) => bytes[i]);
    }),
  );

  static Future<void> compact(String root) => Isolate.run(
    () => using((arena) {
      final compact = _eng.dylib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>)
      >('hdrer_project_compact_v1');
      if (compact(root.toNativeUtf8(allocator: arena)) != 0) {
        throw StateError('Cannot clear alignment cache. Finish the render and verify its originals first.');
      }
    }),
  );

  /// Number of completed stages (0..5) for a project.
  static Future<int> completed(String root) => Isolate.run(
    () => using((arena) {
      final out = arena<ffi.Uint32>();
      final code = _eng.api.hdrer_project_completed(
        root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        out,
      );
      if (code != 0) {
        throw StateError('Cannot read project ($code)');
      }
      return out.value;
    }),
  );

  /// Invalidate a stage and all later generated artifacts.
  static Future<void> reset(String root, int stage) => Isolate.run(
    () => using((arena) {
      final code = _eng.api.hdrer_project_reset(
        root.toNativeUtf8(allocator: arena).cast<ffi.Char>(),
        stage,
      );
      if (code != 0) {
        throw StateError('Reset failed ($code)');
      }
    }),
  );

  /// Request cancellation of the stage running for [root] via the atomic
  /// native token when available, plus the `.flutter-cancel` file fallback.
  static void cancelRun(String root) {
    final address = _cancelTokenAddresses[root];
    if (address != null && address != 0) {
      try {
        _eng.dylib.lookupFunction<_TokenCancelNative, _TokenCancelDart>('hdrer_cancel_token_cancel')(
            ffi.Pointer<ffi.Void>.fromAddress(address));
      } catch (_) {
        // Fall through to the file flag below.
      }
    }
    try {
      File('$root/.flutter-cancel').writeAsStringSync('cancel');
    } catch (_) {}
  }

  /// Run a single project stage with progress reporting and cancellation.
  static Future<void> run(
    String root,
    int stage,
    void Function(double) onProgress, {
    void Function(String)? onDetail,
  }) async {
    final port = ReceivePort();
    final sub = port.listen((message) {
      if (message is double) onProgress(message);
    });
    final send = port.sendPort;
    final previous = onDetail == null ? null : await NativeProgressReport.read(root);
    String? serial = previous?.serial;
    String? detail;
    Future<void>? pending;
    Future<void> readLatest() async {
      final report = await NativeProgressReport.read(root);
      if (report == null || report.stage != stage || report.serial == serial) return;
      serial = report.serial;
      detail = report.message;
      onDetail?.call(report.message);
    }
    final timer = onDetail == null ? null : Timer.periodic(const Duration(seconds: 1), (_) {
      if (pending != null) return;
      pending = readLatest().whenComplete(() { pending = null; });
    });
    final tokenAddress = _createCancelToken(root);
    Object? failure;
    StackTrace? trace;
    try {
      await _runStage(root, stage, send, tokenAddress);
    } catch (error, stack) {
      failure = error;
      trace = stack;
    } finally {
      _destroyCancelToken(root, tokenAddress);
      timer?.cancel();
      await pending;
      if (onDetail != null) await readLatest();
      await sub.cancel();
      port.close();
    }
    if (failure != null) {
      if (detail != null && !_cancelled(root)) {
        throw StateError('$failure · Last native operation: $detail');
      }
      Error.throwWithStackTrace(failure, trace!);
    }
  }

  // Keep the worker closure in a separate scope: the UI callback and
  // ReceivePort must never be captured by the isolate.
  static Future<void> _runStage(
    String root,
    int stage,
    SendPort send,
    int tokenAddress,
  ) => Isolate.run(() {
    final clock = Stopwatch()..start();
    var lastSent = -1000;
    final callback =
        ffi.NativeCallable<hdrer_project_progressFunction>.isolateLocal((
          ffi.Pointer<ffi.Void> context,
          int done,
          int total,
        ) {
          final now = clock.elapsedMilliseconds;
          if (now - lastSent >= 250 || (total > 0 && done == total)) {
            send.send(total == 0 ? 0.0 : done / total);
            lastSent = now;
          }
          return _cancelled(root) ? 1 : 0;
        }, exceptionalReturn: 1);
    try {
      using((arena) {
        final rootPtr = root.toNativeUtf8(allocator: arena).cast<ffi.Char>();
        final int code;
        if (tokenAddress != 0 &&
            _eng.dylib.providesSymbol('hdrer_project_run_v2')) {
          final runV2 = _eng.dylib.lookupFunction<_ProjectRunV2Native, _ProjectRunV2Dart>('hdrer_project_run_v2');
          code = runV2(
            rootPtr,
            stage,
            callback.nativeFunction,
            ffi.nullptr,
            ffi.Pointer<ffi.Void>.fromAddress(tokenAddress),
          );
        } else {
          code = _eng.api.hdrer_project_run(
            rootPtr,
            stage,
            callback.nativeFunction,
            ffi.nullptr,
          );
        }
        if (code != 0) {
          if (code == 5 || _cancelled(root)) {
            throw StateError('Cancelled.');
          }
          final hint = switch (stage) {
            0 =>
              'Registration failed. Check image dimensions, sharpness and overlap.',
            1 =>
              'Calibration failed. Check exposure metadata and camera response.',
            2 =>
              'Merge or stitch failed. Check overlap, moving subjects and lens settings.',
            3 => 'Master write failed. Check available storage.',
            _ =>
              'Preview generation failed. Check storage and output dimensions.',
          };
          throw StateError('$hint (native status $code)');
        }
      });
    } finally {
      callback.close();
    }
  });
}
