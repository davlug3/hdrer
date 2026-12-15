# HDRer portable core

First incremental port, not an Android or iOS application yet. Existing Python and Termux workflows remain the reference and are not replaced by this library.

## Implemented

- Versioned C ABI callable from C++, JNI and Objective-C++/Swift bridges.
- Coherent BGR HDR merging of pre-aligned 8-bit exposures using a supplied camera response LUT; reference-first motion rejection, 7×7 dilation, clipping and coverage diagnostics.
- Bounded row-range output with three-row motion halo. Caller manages input storage and output buffers. For very wide images request fewer rows to reduce memory.
- Shared-key 16-bit sRGB display encoding; the linear HDR input is not modified.
- C caller smoke test and numerical parity checks against the Python engine.
- Desktop CMake build plus Android/iOS ARM64 cross-compilation workflow. These are libraries, not APKs or IPAs.

## Build and verify

```sh
cmake -S core -B build/core -DHDRER_SHARED=ON -DCMAKE_BUILD_TYPE=Release
cmake --build build/core --parallel
ctest --test-dir build/core --output-on-failure
python core/tests/parity.py build/core/libhdrer_core.so
```

Use libhdrer_core.dylib on macOS. Python parity requires NumPy and OpenCV; the C++ library itself does not. API declarations and buffer contracts are in include/hdrer/core.h. Input arrays must not alias output arrays. Frames must already be aligned, BGR interleaved, and consistent in exposure metadata. Mask values are bytes (zero invalid). The response LUT and shared tone mapping key must be calculated by the caller. On any nonzero status, discard outputs for that call. Call in sequential strips and check cancellation between calls.

## Porting milestones

1. Shared ABI, radiance merge, tone mapping, parity and cross-build gates (this change).
2. Camera metadata/response calibration, image import, registration and explicit masks. Port RGBE codec and disk-backed stage/checkpoint storage. Add real bracket datasets and parity for alignment.
3. Planar/rotational geometry, seam selection and tiled panorama blending; RAW development and export codecs. Verify native-size outputs and reject unsupported input.
4. Android Kotlin/Compose app and JNI bridge, iOS SwiftUI app and Objective-C++ bridge. Photo/file pickers, stage controls, progress/cancellation, diagnostic viewer, storage cleanup and exports. Maintain a common stage contract.
5. Signed APK for personal installation. Unsigned iOS build package for compatible user-managed provisioning/SideStore; actual installation needs signing and periodic renewal. No store publication or cloud rendering is required.

The core currently has no file codec, EXIF reader, registration, calibration, panorama compositor, RAW decoder, mobile UI or signing support. CI compilation does not establish performance, iPhone compatibility or actual visual improvement. Verify on physical devices before declaring a release.
