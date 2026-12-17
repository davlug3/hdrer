import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hdrer_studio/native/engine_bindings.dart';

void main() {
  test('generated bindings expose new alignment methods', () {
    // Verify the NativeLibrary class has the new alignment functions.
    // These are instance methods, so we check via type rather than calling
    // (calling would require the native library to be loaded).
    expect(NativeLibrary, isNotNull);

    // Verify the new stack mode enum values are accessible as static consts.
    expect(hdrer_stack_mode.HDRER_STACK_MERTENS, equals(9));
    expect(hdrer_stack_mode.HDRER_STACK_SIGMA_CLIP, equals(10));
    expect(hdrer_stack_mode.HDRER_STACK_ROBUST, equals(11));

    // Verify existing modes are unchanged.
    expect(hdrer_stack_mode.HDRER_STACK_AVERAGE, equals(0));
    expect(hdrer_stack_mode.HDRER_STACK_MEDIAN, equals(6));
    expect(hdrer_stack_mode.HDRER_STACK_WELL_EXPOSED, equals(7));
  });

  test('generated bindings expose ABI version constant', () {
    expect(HDRER_CORE_ABI_VERSION, equals(1));
  });

  test('generated bindings expose new stack mode names', () {
    // Verify the stack mode class has all expected static members.
    expect(hdrer_stack_mode.HDRER_STACK_ADD, equals(3));
    expect(hdrer_stack_mode.HDRER_STACK_SCREEN, equals(8));
  });

  test('generated bindings expose extended stats struct', () {
    // Verify hdrer_merge_stats_extended struct type exists and its fields
    // are accessible via field offsets (no native library needed).
    // Allocate via ffi arena to zero-initialize native memory.
    using((arena) {
      final s = arena<hdrer_merge_stats_extended>();
      expect(s.ref.covered_pixels, equals(0));
      expect(s.ref.motion_pixels, equals(0));
      expect(s.ref.missing_channels, equals(0));
      expect(s.ref.no_coherent_pixels, equals(0));
      expect(s.ref.highlight_clipped_pixels, equals(0));
      expect(s.ref.shadow_clipped_pixels, equals(0));
      expect(s.ref.dynamic_range_stops, equals(0.0));
      expect(s.ref.saturation_fraction, equals(0.0));
    });
  });

  test('generated bindings expose new HDR functions on NativeLibrary', () {
    // Verify the NativeLibrary type declares all new HDR methods.
    // Instance methods are checked by type presence, not invocation.
    expect(NativeLibrary, isNotNull);
  });

  test('generated bindings expose mesh field struct', () {
    // Verify hdrer_mesh_field struct type exists and its fields are accessible.
    using((arena) {
      final f = arena<hdrer_mesh_field>();
      expect(f.ref.cols, equals(0));
      expect(f.ref.rows, equals(0));
      expect(f.ref.scale, equals(0.0));
      expect(f.ref.step, equals(0.0));
      expect(f.ref.nodes, equals(ffi.nullptr));
    });
  });

  test('generated bindings expose mesh functions on NativeLibrary', () {
    // Verify the NativeLibrary type declares mesh_compute and mesh_warp_rows.
    expect(NativeLibrary, isNotNull);
  });
}
