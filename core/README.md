# HDRer portable core

Native C++ processing engine used by the Flutter Android/iOS application. Python is retired as a production engine; remaining Python code is historical migration reference only and is not part of supported builds or CI.

## Implemented

- Versioned C ABI callable from C++, JNI and Objective-C++/Swift bridges.
- Coherent BGR HDR merging of pre-aligned 8-bit exposures using a supplied camera response LUT; reference-first motion rejection, 7×7 dilation, clipping and coverage diagnostics.
- Bounded row-range output with three-row motion halo. Caller manages input storage and output buffers. For very wide images request fewer rows to reduce memory.
- Shared-key 16-bit sRGB display encoding; the linear HDR input is not modified.
- Callback-based Radiance RGBE scanline codec, standard -Y +X orientation, bounded-width reader/writer and explicit incomplete-write checks.
- Response validation/monotonization, inverse-sRGB LUT and sampled shared exposure key.
- Versioned RAW sensor profile with per-channel black/white levels, spatial black-level pattern preservation, channel-aware clipping masks, and optional calibrated shot/read-noise coefficients. Unknown noise coefficients remain explicitly uncalibrated.
- C/C++ regression tests for merge, motion, display, stack, geometry, and the versioned RAW sensor-profile contract.
- Gyro module (`gyro.h`): sidecar schema-v2 parsing, integration, rolling-shutter unwarp, rotation prior with image-based verification; divergent gyro is reported and never forced.
- Native DNG writer (`dng.h`, wire format, exclusive-create), EXR half-precision output with `whiteLuminance`, and RGBE v2 metadata (`EXPOSURE`/`PRIMARIES`/`WHITE-POINT`) with deterministic caller-chosen exposure scaling.
- Atomic cancel token (`hdrer_project_run_v2`, `HDRER_CANCELLED`) and per-stage `telemetry.json` (elapsed + peak RSS). Core language standard is C++20; no `-ffast-math`.
- Ultra HDR: gain-map computation, `hdrgm` XMP, and MPF assembly (`ultra_hdr.h`) used by project export format 3; external-reader compatibility unverified. CCT camera color (`src/camera_color.h`) is recorded per RAW project (`raw-camera-color.txt`) while LibRaw still owns RAW color. Semantic proxy (`semantic.h`) is a deterministic heuristic wired only into chroma NR scaling.
- Desktop CMake build plus Android/iOS ARM64 cross-compilation workflow. These are libraries, not APKs or IPAs.

## Build and verify

```sh
cmake -S core -B build/core -DHDRER_SHARED=ON -DCMAKE_BUILD_TYPE=Release
cmake --build build/core --parallel
ctest --test-dir build/core --output-on-failure
```

Use libhdrer_core.dylib on macOS. The portable C++ core has no Python or pip dependency. API declarations and buffer contracts are in include/hdrer/core.h. Input arrays must not alias output arrays. Frames must already be aligned, BGR interleaved, and consistent in exposure metadata. Mask values are bytes (zero invalid). The response LUT and shared tone mapping key must be calculated by the caller. On any nonzero status, discard outputs for that call. Call in sequential strips and check cancellation between calls.

## Porting milestones

1. Shared ABI, radiance merge, tone mapping, parity and cross-build gates (this change).
2. Camera metadata/response calibration, image import, registration and explicit masks. Port RGBE codec and disk-backed stage/checkpoint storage. Add real bracket datasets and parity for alignment.
3. Planar/rotational geometry, seam selection and tiled panorama blending; RAW development and export codecs. Verify native-size outputs and reject unsupported input.
4. Android Kotlin/Compose app and JNI bridge, iOS SwiftUI app and Objective-C++ bridge. Photo/file pickers, stage controls, progress/cancellation, diagnostic viewer, storage cleanup and exports. Maintain a common stage contract.
5. Signed APK for personal installation. Unsigned iOS build package for compatible user-managed provisioning/SideStore; actual installation needs signing and periodic renewal. No store publication or cloud rendering is required.

The optional OpenCV module now includes disk-backed single-angle and planar multi-angle project workflows used by Android and iOS, calibrated sensor-noise ingestion (profile v2), and gyro-guided registration. The native engine is not yet feature-complete against all historical workflows: full 360 closure, NEON/thread-pool/GPU-ring performance work, Ultra HDR file embedding, and complete diagnostics remain outstanding. CI compilation does not establish performance, iPhone compatibility or actual visual improvement. Verify on physical devices before declaring a release.

## RGBE streaming

See include/hdrer/codec.h. Native callers supply read/write callbacks on a buffered file or stream. Close handles after errors. Write into a new temporary file, finish all rows, close/flush the platform stream, and publish without replacing an existing file. The codec does not create or rename files itself. It limits width to 32767 pixels and total area to 200 MP; it does not rescale. RGBE is shared-exponent quantization rather than lossless float storage. Response utilities do not estimate a camera response from brackets; the optional OpenCV module provides estimation separately.

## Optional native photo module

Build with `-DHDRER_WITH_OPENCV=ON` and the pinned OpenCV 5.1 development SDK (core, imgcodecs, imgproc, features2d, calib3d, photo). The standalone metadata parser is part of all builds. See include/hdrer/photo.h. JPEG and grayscale/RGB 8-bit PNG are supported; unsupported depth, transparency, malformed recognized metadata and missing required bracket exposure data are rejected. Metadata parsing is bounded and does not claim to validate every aspect of a file; pixel decoding is separate. No EXIF subprocess is needed. Preserve encoded orientation, and normalize it explicitly at import. Registration uses exposure-normalized scene-linear proxies (per-frame percentile stretch, then CLAHE for matching only — never from scoring or rendered radiance), with SIFT/RootSIFT, mutual matches, similarity/affine/homography selection and overlap checks; `hdrer_register_pair_gyro_v1` additionally unwarps rows and verifies the gyro prior against the image homography. A verified phase-correlation translation fallback and up to three ranked references are now available in the staged workflow. ECC refinement and optical-flow mesh refinement are exposed in the native API; mesh output preserves the caller buffer, uses the actual proxy scale, requires a step-spaced grid covering the full proxy, and bilinearly interpolates displacement between nodes. Regression coverage checks undersized-grid rejection, full-frame strip consistency and a spatially varying displacement field. Held-out mesh validation, fold-over/strain rejection, AKAZE fallback and intermediary rescue remain pending. Strip warping uses explicit validity masks; callers must check overall coverage before merging. Debevec calibration selects a deterministic 16x16 grid of common valid samples, so exact equality with historical randomized reference sampling is not expected. The dedicated Linux OpenCV CI job checks synthetic import/alignment/warp/calibration. The dependency-free core still has its own cross-builds. The separate mobile application workflow now attempts to compile the full OpenCV module for Android and iOS. Physical-device verification remains outstanding.

## Staged single-angle projects

See include/hdrer/project.h. Create a new private app-owned directory from 2–16 JPEG/PNG originals. Copies and fixed metadata are stored in input/ and project.txt. Required EXIF fields, compatible metadata and distinct exposures are enforced; non-normal orientation is currently rejected. Select calibrated response or explicit standard inverse sRGB at creation (the latter uses a unit-normalized LUT, not a measured response).

Stages 0–4: register, calibrate, merge, master, preview. Each publishes a complete directory by rename only after success. Registration uses ranked reference candidates and requires all brackets to align with at least 65% valid area. Temporary files are retried, and completed earlier stages survive cancellation. Mapped full-resolution buffers reserve storage before writes. A project lock serializes stage calls; it does not guarantee recovery from device/storage failure. Reset invalidates only the selected stage and later generated outputs. Export previous results before resetting. Export paths are master/panorama.hdr and preview/preview.png; thumbnail.png is a bounded display derivative. Stage outputs are app-owned and must not be edited by external processes. Camera metadata/registration/codec limitations remain as above. Working memory includes up to two decoded input frames plus proxies and mapped intermediates; do not claim support for every 200 MP input on a phone.

## Native planar panorama primitives

The optional OpenCV module now provides include/hdrer/panorama.h. Supply two to sixteen unordered full-resolution BGR8 reference images, then solve the verified RootSIFT overlap graph. The solver rejects disconnected graphs, insufficient inlier coverage, flips, perspective horizons, excessive local distortion, inconsistent loops and canvas limits. It chooses a stable actual reference and translates into positive canvas coordinates without rescaling. The initial native compositor blends float32 scene-linear views in caller-sized strips (up to 128 rows), using inverse bilinear sampling, explicit masks and bounded view-edge feather weights. Masked samples cannot darken valid neighbors. Inputs must share one camera response and exposure scale. There is no per-view exposure correction or tone mapping. This is the first planar feather implementation; spherical/cylindrical projection, graph-cut seams and multiband blending remain separate native parity work. Synthetic geometry, loop consistency, invalid input, canvas limit and strip/coverage tests run in OpenCV CI. Native grouped project orchestration and mobile angle selection now use the shared response as described below; do not independently calibrate each angle and stitch the results as though they share a response.

## Grouped panorama projects

The project ABI accepts explicit consecutive angle groups using hdrer_project_create_grouped: 1–16 groups, 2–16 bracket photos per group, 64 photos total. Existing HDRER1 projects remain valid; multi-angle projects use an HDRER2 manifest. Every group must have distinct shutter exposures, and all photos must have compatible camera/exposure metadata. Select only overlapping views of the same scene. Calibration estimates a single Debevec curve from the first angle, or uses the explicitly selected inverse-sRGB approximation, and that one curve is used for every angle. The five-stage workflow stays compatible: register all groups, calibrate shared response, solve planar geometry/merge each angle/compose, export master, generate preview. The third stage publishes only completed panorama buffers, canvas dimensions and a geometry report (anchor, overlap count, maximum loop error, coverage, per-angle transforms); temporary per-angle merged arrays are discarded after successful composition. Rerunning this stage preserves registration, the shared LUT and originals. No automatic crop, rescaling, spherical fallback, multiband seam blending, or independent radiometric normalization. Grouped tests cover valid and invalid grouping, unordered overlapping views, shared response, original preservation, cancellation and reruns. Physical phone performance remains unverified.
