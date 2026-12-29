# Executive Architectural Scorecard — davlug3/hdrer (Active Native Codebase)

> Scope: `app/`, `core/`, `native/`, `mobile/` (excluding `mobile/vendor/`), `ios/`, `tests/`, `CMakeLists.txt`, `HDRerCore.podspec`. All root-level `.py` modules and markdown documentation are explicitly out of scope (Python retired).
> Status: **All 12 pillars complete.** Reports: `01-capture-imu.md`, `01-capture-direct.md`, `02-05-core-imaging.md`, `06-10-radiance-color-codec.md`, `07-09-gpu-ffi-build.md`, `11-12-neural-tests.md`.

## 1. Health Ratings (1–10)

| Area | Rating | Rationale |
|---|---|---|
| `app/` (Flutter UI + platform channels + FFI bindings) | **6.5 / 10** | Strong C ABI version negotiation (`app/lib/native/engine.dart:14,28-47`), disciplined `Isolate.run` + `using((arena))` FFI hygiene (`:64-577`), 24 `flutter_test` files, honest capability schema (`camera_capabilities.dart`). Weakened by filesystem-polled cancellation (`.flutter-cancel`, `<16 ms` impossible), disk round-trip for GPU proof (`gpu_proof.dart:45-70`), and generated-source drift (`configure.rb:71-90,124-143`). |
| `core/` (shared C++17/C ABI engine) | **4.5 / 10** | Genuine scene-linear float32 spine: exposure normalization, spherical/cylindrical projection, graph-cut seams, 4-band float64 undecimated Laplacian blend without clipping (`project.cpp:668-773`, `rotation.cpp:21-100`, `multiband.h:8-78`), EXR float32 + ICC v4 display colorimetry with Bradford adaptation (`display_color.h:47-50`, `display_project.inc:106-140`), deterministic checkpointed 5-stage pipeline (`project.cpp:82-106,129-136`). But sharpness/reference selection is display-space CLAHE Laplacian with RAW median-exposure heuristic (`project.cpp:326-336`, `raw_project.inc:351-357`); alignment ignores exposure/ISO and rejects ISO-varying brackets (`photo.cpp:139-191`, `metadata.cpp:171`); `sensor_profile.h` noise model is dead code (`core.cpp:80-81`); no DNG writer/tags, Ultra HDR gain map, CCT/CalibrationTransform1/2, FBG/Local Laplacian/AgX, lens-shading, PDAF, hot-pixel, Tukey, Hann, or HDR+ Wiener shrinkage; C++17 scalar single-threaded with per-pixel heap allocation (`stack.cpp:156-158`); zero neural primitives. |
| `mobile/` (Android Kotlin/Camera2 + Vulkan/Metal rank) | **5.5 / 10** | Careful Camera2 manual control, strict `Image.timestamp == SENSOR_TIMESTAMP` pairing, atomic `.part`→`renameTo` DNG commit, shared Vulkan/Metal rank kernel with bit-exact parity self-test (`dispatch.h:69-72`). Weakened by `maxImages = 9` with live `Image` held through `DngCreator.writeImage`, no `<2ms` drain/DMA arena, no IMU/ZSL, no guaranteed stream-combination check, `analysisReader` listener leak, and per-tile synchronous GPU fence wait. |
| `ios/` (Swift/AVFoundation + ObjC++ bridge) | **4.5 / 10** | Functional `AVCapturePhotoBracketSettings` manual exposure/ISO bracket, correct `CVPixelBufferLockBaseAddress(.readOnly)` + `defer` unlock (`ProCamera.swift:395-396`), metadata sidecars. But OIS hard-disabled (`:242`), `isLensStabilizationEnabled` never set (`:357-363`), no ProRAW/DNG tag preservation, no `CoreMotion` in podspec (`HDRerCore.podspec:18`), no `AVCaptureDataOutputSynchronizer`, out-of-order bracket naming, partial-file leaks on error. |
| End-to-end cross-platform parity | **5 / 10** | Android exposes OIS + AF/focus bracketing + manual WB Kelvin + physical-lens routing; iOS rejects OIS, focus brackets, zoom >1, and kelvin-tint differences; no shared IMU, ZSL, or sensor-profile contract; `ios/HDRer/Bridge.mm` creates a second native entry path alongside Flutter `dart:ffi`. |

## 2. Top 5 Critical Bugs, Memory Hazards & Performance Bottlenecks (verified)

1. **DMA starvation: live `Image` held across `DngCreator.writeImage()` (Android)** — `app/platform/android/ProCamera.kt:203,667-685,1035-1078,1082-1111`. `ImageReader(maxImages = maxFrames + 2 = 9)` is below `burstSize + 4 = 11`; each acquired `Image` stays locked through full RAW encode + `fd.sync()` before `image.close()` in `writeFrame`'s `finally`. A 7-frame 50 MP burst can hold ~9 × 50–100 MB GraphicBuffers plus DngCreator scratch, risking `onCaptureBufferLost`, timeout, or OOM. No `<2ms` memcpy-to-arena, no `rowStride` stripping for JPEG (`:1104-1106`).

2. **Dead radiometric noise model + saturation fallback leak (core)** — `core/include/hdrer/sensor_profile.h:22-27,90-98` defines `σ² = g·S + r` but has **zero callers in `core/src`**; `core/src/raw_project.inc:61-70` leaves `noise_calibrated=false`. Merging uses a `well²` clipping-distance heuristic (`core/src/core.cpp:34-39,80-81,175-176`) and exposure-time weighting (`raw_project.inc:617-618`), while the `fallback` path only checks `o.valid` (`core.cpp:73-74,119`) so clipped pixels can be emitted; `highlight_clipped_pixels` stats semantics also mismatch its header contract (`core/include/hdrer/core.h:71` vs `core.cpp:436-438`), and `algorithm==3` ("local deghost") is a no-op (`core.cpp:366-402`).

3. **No gyro/IMU, ZSL ring, or rolling-shutter priors end-to-end** — zero `Sensor.TYPE_GYROSCOPE`, `CMMotionManager`, lock-free timestamp-keyed ring, or `SENSOR_ROLLING_SHUTTER_SKEW` ingestion across `app/platform/android/ProCamera.kt`, `app/platform/ios/ProCamera.swift`, `HDRerCore.podspec:18`, and `core/`. `core/src/overlap_quality.inc:114-146` is an explicitly nonphysical row-affine residual. Handheld yaw/pitch/parallax alignment and lucky-imaging gating are impossible; the 2–5 s countdown (`app/lib/pro_camera.dart:461-466`) actively worsens temporal proximity.

4. **Non-scene-linear sharpness/reference selection and exposure-blind alignment** — `core/src/project.cpp:326-336` ranks per-frame CLAHE BGR8 Laplacian variance (violating the "no independent per-view tone mapping before a true HDR stitch" invariant), `core/src/raw_project.inc:351-357` picks the median-exposure RAW frame without sharpness scoring, and `core/src/analyze.cpp:75-186` has no scorer. `core/src/photo.cpp:26-35,139-191` matches 8-bit CLAHE proxies with no `(RefExp*RefISO)/(AltExp*AltISO)` normalization, no 2×2 Bayer-quad proxy, no SAD/Census; `core/src/metadata.cpp:171` *rejects* ISO-varying brackets instead of normalizing them; `core/src/bracket_alignment.inc:13,35-38,40-60` has a half-pixel coordinate mismatch and no Jacobian/strain gate.

5. **Synchronous "parity-checking" GPU path + scalar C++17 core + file-polled cancellation** — `core/src/stack_compute.h:24-60`, `mobile/compute/dispatch.h:22-46`, `rank_vk.cpp:113-134`, `rank.mm:35-49` pack each 32,768-pixel tile into a mapped host buffer, block on `vkWaitForFences`/`waitUntilCompleted`, then fully re-verify on CPU behind a `try_to_lock` mutex; no `AHardwareBuffer`/`CVPixelBuffer` zero-copy, no device-lost recovery. Core is C++17 (`core/CMakeLists.txt:48`), single-threaded scalar with zero NEON/Highway and per-pixel `std::vector` allocation (`core/src/stack.cpp:156-158`). Cancellation is `.flutter-cancel` file polling (`engine.dart:51,546`) with no `std::atomic<bool>` inside native loops, so `<16 ms` abort is unattainable.

### Other verified high-severity defects (see detailed reports)
- `app/platform/android/ProCamera.kt:885-898,958-995` — `LENS_FOCUS_DISTANCE` never pinned when locking `CONTROL_AF_MODE_OFF`; RAW burst path never sets `CONTROL_AF_MODE_OFF`.
- `app/platform/android/ProCamera.kt:697,755,589` — `analysisReader` listener never detached before `close()` (native buffer leak / use-after-close race).
- `app/platform/android/ProCamera.kt:1119-1158` — sidecar lacks `SENSOR_ROLLING_SHUTTER_SKEW`, `SENSOR_NOISE_PROFILE`, `SENSOR_DYNAMIC_BLACK_LEVEL`, `STATISTICS_LENS_SHADING_CORRECTION_MAP`, `STATISTICS_FACES`.
- `app/platform/ios/ProCamera.swift:242,282-285,361-363` — OIS rejected; `isLensStabilizationEnabled = true` omitted; no ProRAW tag preservation; `didFinishProcessingPhoto` (`:428-471`) leaks partial files on write error.
- `core/src/raw_project.inc:58-80,246-266` / `core/src/grade.h:181-182` — 4-channel black/white levels and `black_pattern` parsed but never consumed; no flat-field/lens-shading, PDAF, or hot-pixel suppression (only display-space vignette).
- `app/platform/configure.rb:71-90,124-143` — generated checked-in Kotlin/Swift copies create a template drift hazard on every platform edit.
- `core/src/raw_metadata.h:8-38`, `raw_project.inc:83-92,294` — no DNG writer and none of `ACTIVE_ARRAY_SIZE`, `ColorMatrix1/2`, `ForwardMatrix1/2`, `LensShadingMap`, `BaselineExposure`; camera colorimetry from LibRaw is discarded after linearization.
- `core/src/quality_export.inc:32-98`, `display_project.inc:141-168`, `project.cpp:1389,1441` — no Ultra HDR / ISO 21496-1 gain map or Apple Adaptive HDR; EXR is uncompressed float32 only (no half option, no `whiteLuminance`), RGBE has no chromaticity/exposure metadata (`codec.cpp:51-60,177`).
- `core/src/photo_edits.h:108-112`, `display_project.inc:2-4,40,53-79`, `display_color.h:94` — white balance is unitless R/B gain (no CCT/CalibrationTransform1/2); LTM is a documented 64-cell coarse approximation (no FBG/Local Laplacian/AgX; "ACES" is the Narkowicz rational fit).

## 3. Pillar Coverage Matrix

| Pillar | Status | Report |
|---|---|---|
| 1. Capture, ZSL ring buffer, gyro-IMU | PARTIAL (capture solid; ZSL + IMU absent) | `01-capture-imu.md`, `01-capture-direct.md` |
| 2. Reference frame selection | PARTIAL / BUGGY (display-space CLAHE; RAW median-exposure) | `01-capture-imu.md`, `02-05-core-imaging.md` |
| 3. Alignment, gyro priors, flow | PARTIAL / BUGGY (no radiometric norm, gyro, SAD/Census, strain gate) | `02-05-core-imaging.md` |
| 4. Merging & ghost rejection | PARTIAL / BUGGY (dead noise model, fallback leak, no Tukey/Hann/Wiener) | `02-05-core-imaging.md` |
| 5. Sensor physics & optical integrity | MISSING (metadata scaffold only) | `02-05-core-imaging.md` |
| 6. Radiance, panorama, DNG/EXR | PARTIAL (linear core strong; DNG writer/tags missing, EXR metadata incomplete) | `06-10-radiance-color-codec.md` |
| 7. GPU compute & zero-copy | PARTIAL (narrow rank kernel, no zero-copy) | `07-09-gpu-ffi-build.md` |
| 8. C++20/23, SIMD, thread pool | PARTIAL (C++17, scalar, single-threaded) | `07-09-gpu-ffi-build.md` |
| 9. Flutter FFI & isolates | PARTIAL (good ABI/isolates; file-polled cancel) | `07-09-gpu-ffi-build.md` |
| 10. Color science, LTM, gain maps | PARTIAL (Bradford/display primaries/ICC strong; CCT matrices, FBG/LL/AgX, Ultra HDR gain maps missing) | `06-10-radiance-color-codec.md` |
| 11. On-device neural primitives | MISSING (1.0/10; offline posture present) | `11-12-neural-tests.md` |
| 12. Degradation, determinism, tests | PARTIAL (deterministic; 4-code enum, no golden PSNR/SSIM) | `11-12-neural-tests.md` |
