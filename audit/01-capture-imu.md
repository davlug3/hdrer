# Audit 01 — Pillar 1 (Pro Camera, ZSL Ring Buffer, Gyro-IMU Sync) & Pillar 2 (Reference Frame Selection / Lucky Imaging / Spatio-Temporal Gating)

**Target:** active native codebase of `davlug3/hdrer` (offline computational photography studio)
**Scope:** `app/`, `core/`, `native/`, `mobile/` (excluding `mobile/vendor/`), `ios/`, `tests/`, `CMakeLists.txt`, `HDRerCore.podspec`. All root-level `.py` files and all Markdown documentation ignored; Python treated as retired.
**Method:** full line-by-line read of the requested files plus cross-checks against `core/src/project.cpp`, `core/CMakeLists.txt`, `app/platform/android/CMakeLists.txt`, `HDRerCore.podspec`, and `tests/` for P2 placement and test coverage. No source files were modified.
**Date:** 2026-12-30

---

## Executive summary

The current capture stack is a **manual-exposure still bracket engine**, not a ZSL / IMU-synchronized pro camera and not a lucky-imaging selector.

* **What works:** Android Camera2 manual RAW_SENSOR + preview session with strict `Image.timestamp == SENSOR_TIMESTAMP` pairing, AWB/AF/OIS/EIS control negotiation, JPEG sidecar metadata, iOS `AVCapturePhotoBracketSettings` with manual exposure/ISO bracket, correct `CVPixelBufferLockBaseAddress`/`UnlockBaseAddress`, and an accurate Dart↔native EV quantization contract.
* **What is fundamentally absent (both platforms):** `TEMPLATE_ZERO_SHUTTER_LAG`, a pre-trigger ZSL ring buffer, `Sensor.TYPE_GYROSCOPE` / `CMMotionManager`, `AVCaptureDataOutputSynchronizer`, a timestamp-keyed lock-free IMU ring, rotation priors / rolling-shutter skew compensation, peak-gyro / AF / AE / shutter-duration pre-shutter gating, Bayer-phase-safe brightness-normalized sharpness, center/face ROI weighting, `STATISTICS_FACES`, `SENSOR_ROLLING_SHUTTER_SKEW`, `SENSOR_NOISE_PROFILE`, `SENSOR_DYNAMIC_BLACK_LEVEL`, and `STATISTICS_LENS_SHADING_CORRECTION_MAP`. A grep for `TYPE_GYROSCOPE|CMMotionManager|angularVelocity|ZERO_SHUTTER_LAG|DataOutputSynchronizer|isLensStabilizationEnabled|ROLLING_SHUTTER|NOISE_PROFILE|DYNAMIC_BLACK_LEVEL|LENS_SHADING_CORRECTION_MAP|STATISTICS_FACES` across the entire in-scope tree returns **zero** hits. `HDRerCore.podspec:18` does not even link `CoreMotion`.
* **P2 sharpness/reference selection is in the wrong file and violates HDR rules:** `core/src/analyze.cpp` contains no sharpness scoring or reference selection at all — only duplicate detection, geometric grouping and project-type suggestion (`analyze.cpp:75-186`). The actual reference selector is `core/src/project.cpp:327-345` (`score()`), which applies **per-view CLAHE** (independent per-view local tone mapping before the HDR stitch, contrary to `AGENTS.md`), uses raw Laplacian std² without `mean²` brightness normalization, is not Bayer-phase-safe, and has no ROI or gyro gating.
* **Concrete hazards:** `ImageReader(maxImages = maxFrames + 2 = 9)` violates `>= burstSize + 4` (`ProCamera.kt:203,667`); `analysisReader` listener is never detached before `close()` (`ProCamera.kt:755,579`); JPEG output writes raw `plane.buffer` without row-stride/padding stripping (`ProCamera.kt:1104-1106`); physical-lens sidecars read logical `CaptureResult` fields (`ProCamera.kt:1020-1034,1125-1155`); iOS `AVCapturePhotoBracketSettings.isLensStabilizationEnabled` is never set and OIS is hard-rejected (`ProCamera.swift:242,283,361-362`).

---

## (a) Per-file health rating (1–10)

| File | Rating | Rationale |
| --- | --- | --- |
| `app/platform/android/ProCamera.kt` | **6/10** | Strong manual Camera2 control surface, strict timestamp/tag pairing, timeout + cleanup; but no ZSL/IMU/motion metadata, `maxImages` too small, no guaranteed stream-combination enforcement, analysis-reader listener leak, no fast-drain/memcpy, physical-lens metadata mismatch, no `LENS_FOCUS_DISTANCE` freeze during RAW burst. |
| `app/android/app/src/main/kotlin/com/hdrer/hdrer_studio/MainActivity.kt` | **6/10** | Byte-identical synced copy of `ProCamera.kt` (`diff -u` = empty; 1227 lines both). All findings and line numbers apply verbatim. Sync strategy is sound; defect surface is duplicated. |
| `app/platform/ios/ProCamera.swift` | **5/10** | Correct bracket/DNG API usage and pixel-buffer locking; OIS explicitly disabled, no `isLensStabilizationEnabled`, no ProRAW opt-in, no motion/IMU sync, no data-output synchronizer, sparse sidecar metadata, strong-self closures, out-of-order bracket file naming risk. |
| `ios/HDRer/HDRerApp.swift` | **7/10** | SwiftUI project manager/bridge only; no capture-engine responsibility. Honest about limitations (`"RAW is not available yet"`, line 437). No IMU/ZSL code by design, but no capture integration path either. |
| `app/lib/pro_camera.dart` | **6/10** | Thorough capability negotiation, persisted settings, bracket preview, file verification; 2–5 s countdown timer is anti-ZSL, static horizon painter has no sensor input, tap-to-focus uses only normalized X, no motion/gyro UI or gating. |
| `app/lib/capture_plan.dart` | **7/10** | Clean, well-validated EV/ISO/focus/exposure planning with correct Camera2 compensation quantization parity; no gyro/shutter-motion/ROI planning. |
| `app/lib/camera_capabilities.dart` | **8/10** | Strict versioned schema-v1 parser, good limits validation; schema has no IMU, ZSL, rolling-shutter or sensor-profile fields. |
| `app/lib/raw_formats.dart` | **9/10** | Minimal, correct extension hint; no defects in scope (RAW validation is delegated to LibRaw). |
| `core/src/analyze.cpp` | **5/10** | Safe bounded proxy decoding, duplicate hashing, geometric grouping, panorama suggestion; **zero** sharpness scoring, reference-frame selection, gyro or gating. Memory-inefficient: holds full file bytes + decoded proxies for all ≤24 inputs simultaneously (lines 80-123). |
| `core/src/metadata.cpp` | **6/10** | Bounds-checked JPEG/PNG/TIFF/EXIF parser with sane size caps; no DNG TIFF tags, no Camera2 sensor metadata keys (`SENSOR_*`, `STATISTICS_*`), no rolling-shutter/noise/black-level fields. |
| `core/CMakeLists.txt` | **7/10** | Correct OpenCV 5.1 pin (`35-38`), C++17, safe build flags; no IMU/capture targets (expected for core). |
| `app/platform/android/CMakeLists.txt` | **7/10** | Minimal wrapper enabling OpenCV+LibRAW; no gyro/camera2 native integration. |
| `HDRerCore.podspec` | **6/10** | Correct C++17 / OpenCV / LibRAW / frameworks for imaging, but **`CoreMotion` missing from `s.frameworks` (line 18)**, confirming no iOS IMU intent. |

---

## (b) Requirement-by-requirement audit

Legend: **PRESENT** = implemented and correct for the requirement; **PARTIAL** = partially implemented with gaps; **MISSING** = no implementation; **BUGGY** = implemented but defective/misleading.

### P1 — Android Camera2 (`app/platform/android/ProCamera.kt`, synced `MainActivity.kt`)

| # | Requirement | Status | Exact refs & root-cause analysis |
| --- | --- | --- | --- |
| A1 | `RAW_SENSOR` with preview `Surface` | **PRESENT** (with a sizing defect, see A2) | `ProCamera.kt:232` (`captureFormat = ImageFormat.RAW_SENSOR`), `:302-306` (`eligibleIds()` requires `REQUEST_AVAILABLE_CAPABILITIES_RAW`), `:655` (`map.getOutputSizes(captureFormat).maxByOrNull`), `:749` (`outputs = mutableListOf(surface!!, reader!!.surface)`), `:802` (`camera.createCaptureSession(outputs, ...)`). Preview is `Surface(SurfaceTexture)` (`:662`), still reader is `ImageReader.newInstance(..., RAW_SENSOR, ...)` (`:668`). Correct fundamental topology for RAW+PRIV. |
| A2 | Guaranteed stream combinations for LIMITED / FULL / LEVEL_3 | **BUGGY** | No inspection of `INFO_SUPPORTED_HARDWARE_LEVEL`, `SCALER_MANDATORY_STREAM_COMBINATIONS` (API 30+), or the Camera2 guaranteed-combination tables anywhere in `openIfReady()`/`:653-820`. The RAW-capability guaranteed row is `PRIV PREVIEW + YUV PREVIEW + RAW MAXIMUM`, but `:659-661` picks preview from `outputs.filter { it.width <= 1920 && it.height <= 1080 }` — on a ≤720p screen `PREVIEW` is ≤1280×720, so selecting 1920×1080 PRIV + 640×480 YUV + RAW MAXIMUM exceeds the guaranteed envelope; session creation can fail or lose frame-rate guarantees. The recovery at `:753-760` only drops the analysis YUV stream and retries; there is **no** fallback to a lower RAW or PRIV size. For LEVEL_3 the 4-stream `PRIV PREVIEW + PRIV 640x480 + YUV/MAX + RAW MAX` combination is never considered. Root cause: resolution selection optimizes aspect ratio/1280 bias (`:660`) instead of querying guaranteed combos. |
| A3 | `TEMPLATE_ZERO_SHUTTER_LAG` vs `TEMPLATE_PREVIEW` vs `captureBurst` | **PARTIAL** | `request()` uses only `TEMPLATE_STILL_CAPTURE` / `TEMPLATE_PREVIEW` (`:846`), and `captureStill()` uses `session!!.captureBurst(requests, callback, worker)` for RAW brackets (`:1030`) or `capture()` for singles (`:1031`). `TEMPLATE_ZERO_SHUTTER_LAG` is absent: no ZSL repeating request, no `CameraCaptureSession.InputConfiguration`, no pre-trigger frame ring. Consequence: every exposure bracket starts strictly **after** the shutter trigger + Dart countdown (`pro_camera.dart:461-466`), so brief transient detail cannot be captured by lucky imaging. |
| A4 | `LENS_OPTICAL_STABILIZATION_MODE_ON` and `CONTROL_VIDEO_STABILIZATION_MODE_OFF` | **PARTIAL** | `supportsOis()` (`:247-250`), `canDisableVideoStabilization()` (`:258-261`), `oisMatches()` (`:263-269`), `request()` sets EIS OFF whenever advertised (`:869-870`) and OIS ON/OFF when `OFF` is in available OIS modes (`:871-874`). Defects: (1) `supportsOis()` requires `ON` and result key but does **not** require `OFF`; on a device advertising only `ON`, `ois=true` passes validation (`:474`) while `:871` silently omits the OIS request. (2) When `ON` is not in `availableCaptureResultKeys`, `supportsOis()` returns false and `oisMatches()` returns `true` unconditionally (`:264`), so OIS-on is never actually verified. (3) `oisMatches(result)` and sidecar `actualOisMode` (`:1144`) read the **logical** `TotalCaptureResult` even when a physical lens is selected (`:1017-1024`, `:1112`), so physical-lens OIS confirmation is wrong. |
| A5 | `LENS_FOCUS_DISTANCE` copy when locking `CONTROL_AF_MODE_OFF` | **PARTIAL** | `focus?.let { setCameraKey(CONTROL_AF_MODE, OFF); setCameraKey(LENS_FOCUS_DISTANCE, it) }` (`:895-897`). Non-burst multi-frame sequences snapshot the last AF result into `focus` (`:527-529`), giving AF-mode-OFF + explicit distance. **For the primary RAW burst path this is missing**: `prepareBurst()` (`:955-1009`) leaves `CONTROL_AF_MODE_CONTINUOUS_PICTURE`/`AUTO` and relies on `CONTROL_AF_STATE_FOCUSED_LOCKED` (`:974-980`) followed by `stopRepeating()` + `captureBurst()` (`:1005-1006`, `:1030`); no `LENS_FOCUS_DISTANCE` is copied from `lens` (`:914`) and no `LENS_STATE_STATIONARY` check gates the burst (contrast `focusMatches()` at `:930-933` used for focus brackets). AF can drift between lock confirmation and first exposure. |
| A6 | `ImageReader.maxImages >= burstSize + 4` | **BUGGY** | `maxFrames = 7` (`:203`), but `val buffers = if (captureFormat == ImageFormat.RAW_SENSOR) maxFrames + 2 else 2` (`:667`) → `maxImages = 9`, short of `7 + 4 = 11`. Root cause: assumption that only `burstSize` frames plus 2 spare are needed; Camera2 HALs commonly retain extra buffers for internal pipelines, so a 7-frame `captureBurst` can starve `ImageReader` → `onCaptureBufferLost` (`:1015-1017`) or timeout (`:212-215`). Also `maxFrames + 2` × full-resolution RAW (`:655`, `:668`) can reserve ~360–540 MB of GraphicBuffers on high-MP phones (see C1). |
| A7 | Immediate `memcpy` into pre-aligned native memory & `image.close()` in `<2ms` | **MISSING** | The `Image` is acquired in the listener (`:671`) and retained in `ConcurrentHashMap<Long, Image> images` (`:677`) until `match()` (`:1040-1049`) posts it to the `io` Handler. `writeFrame()` (`:1082-1159`) then performs `DngCreator.writeImage(out, image)` (`:1104`) or `out.channel.write(bytes)` (`:1105-1106`) directly on the `Image`, closing it only in `finally` (`:1110`). There is no pre-aligned native buffer, no `memcpy`, and no `<2ms` release bound; buffer retention spans DNG encoding + `fd.sync()` (`:1108`). This inflates required `maxImages` and risks `ImageReader` buffer exhaustion under burst + thermal throttling. |
| A8 | RowStride padding stripping | **PARTIAL / BUGGY** | Analysis YUV path correctly honours `plane.rowStride` and `plane.pixelStride` (`:733-746`). RAW DNG delegates to `DngCreator.writeImage()` (`:1104`), which handles padding internally. **JPEG path is defective**: `:1104-1106` writes `image.planes[0].buffer` verbatim via `out.channel.write(bytes)` without verifying `rowStride == image.width` or stripping trailing pad bytes per row; any padded JPEG plane produces a corrupt `.jpg`. Additionally `:740` uses absolute `buffer.get(index)` rather than `buffer.get(buffer.position() + ...)`. |
| A9 | Strict `Image.timestamp == SENSOR_TIMESTAMP` matching with leak-free cleanup | **PARTIAL** | Strict equality is implemented: images keyed by `image.timestamp` (`:673-679`), result metadata keyed by `cameraData.get(CaptureResult.SENSOR_TIMESTAMP)` (`:1022-1030`), joined by `match(timestamp)` (`:1038-1078`), with `timestamps` de-duplication (`:676`, `:1045`), `results.putIfAbsent` (`:1027`), `paired` tag check (`:1041-1044`), and `clearPairs()` closing all retained images (`:221-227`, called `:512`, `:561`, `:1046`). **Leak/race gaps:** (1) If `match(timestamp)` throws (`:679`), `retained` is already `true` and `finally` (`:681`) does not close the image; only a subsequent `fail()`→`clearPairs()` frees it. (2) `analysisReader` listener is never set to `null` before `close()` at `:755` and `:589`, so `acquireLatestImage()` can race with teardown and leave an acquired buffer unclosed. (3) `pending` is written on the main thread (`:446`, `:531` on worker) without `@Volatile`, unlike `closed` (`:390`); `armTimeout` deadline (`:212-215`) and `waiting` (`:195`) are non-volatile worker-only state. (4) `captureStill()` requires `SENSOR_TIMESTAMP` on `cameraData` (`:1022`), but for physical-lens routing `resultForActiveCamera()` returns a per-physical `CaptureResult` which may omit `SENSOR_TIMESTAMP` even when the logical `TotalCaptureResult` has it → spurious fail + incomplete sequence. |
| A10 | `SENSOR_ROLLING_SHUTTER_SKEW`, `SENSOR_NOISE_PROFILE`, `SENSOR_DYNAMIC_BLACK_LEVEL`, `STATISTICS_LENS_SHADING_CORRECTION_MAP`, `STATISTICS_FACES` | **MISSING** | None of these five keys is read in `request()` (`:840-899`), sidecar `writeFrame()` (`:1125-1155`), or capability negotiation (`:770-792`). `DngCreator` may embed static noise/black-level tags opportunistically if present in `TotalCaptureResult`, but the app never validates or exports them, and never requests `STATISTICS_FACE_DETECT_MODE` or `STATISTICS_LENS_SHADING_MAP_MODE`. Root cause: sidecar emits only manual-control fields; no sensor-profile capture path exists (contrast `core/include/hdrer/sensor_profile.h`, which is not fed from Camera2). |
| A11 | Physical-lens routing correctness | **BUGGY** | `info` is replaced with physical characteristics (`:628-650`), `setCameraKey()` uses `setPhysicalCameraKey()` (`:825-838`), but `writeFrame()` casts `result as? TotalCaptureResult` (`:1097-1101`, only reachable in DNG mode which is blocked for physical at `:632`), and all sidecar `actual*` values (`:1131-1144`) are read from the **logical** `TotalCaptureResult` passed into `match()`, not from `resultForActiveCamera(data)` (`:1017-1024`). Exposure, ISO, focus, OIS and EIS sidecar fields therefore misreport the physical lens. |

### P1 — iOS (`app/platform/ios/ProCamera.swift`, `ios/HDRer/HDRerApp.swift`)

| # | Requirement | Status | Exact refs & root-cause analysis |
| --- | --- | --- | --- |
| I1 | `AVCapturePhotoOutput` / `AVCapturePhotoBracketSettings` | **PRESENT** | `output = AVCapturePhotoOutput()` (`:62`), added to session (`:180-181`), `maxBracketedCapturePhotoCount` checked (`:212`, `:338`), `AVCaptureManualExposureBracketedStillImageSettings` built from `(times, isos)` (`:357-360`), `AVCapturePhotoBracketSettings(rawPixelFormatType:processedFormat:bracketedSettings:)` (`:361-362`), single-shot `AVCapturePhotoSettings` for `automatic` (`:354-355`). Correct core API choice; `bracketedSettings` homogeneous, count bounded. |
| I2 | `isLensStabilizationEnabled` | **MISSING** | `output.isLensStabilizationDuringBracketedCaptureSupported` is never queried; `settings.isLensStabilizationEnabled` is never set (`:353-376`); capability reply hardcodes `"ois": false` (`:242`); `configure()` rejects `args["ois"] as? Bool == true` (`:283`). On RAW brackets this disables cross-bracket OIS exactly where Apple provides it (`AVCapturePhotoBracketSettings.isLensStabilizationEnabled`, valid when `AVCapturePhotoOutput.isLensStabilizationDuringBracketedCaptureSupported == true`). Also `autoStillImageStabilizationEnabled` is left at default on non-bracket settings (`:355`), which applies digital stabilization and can crop/scale frames differently across a bracket. |
| I3 | `AVCaptureDataOutputSynchronizer` | **MISSING** | Only `AVCaptureVideoDataOutput` + `AVCaptureVideoDataOutputSampleBufferDelegate` (`:63-64`, `:190-196`, `:391-426`). No synchronizer coordinating sample buffers with photo/metadata outputs; comment at `:484-485` explicitly defers analysis-stream verification. Consequently no sample-accurate timestamp alignment between preview/IMU/analysis and stills. |
| I4 | `CVPixelBufferLockBaseAddress` / `UnlockBaseAddress` | **PRESENT** | `:395-396` uses `.readOnly` lock with `defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }`, reads plane 0 base/stride/width/height (`:397-401`), bounded sample grid (`:402-418`), publishes via `NSLock` (`:419-425`). Correct and exception-safe. Minor: no `CVPixelBufferGetDataSize()` bounds check on `y * stride + x`, and full-resolution video pixel buffer is used (`:194-197` sets only pixel format, no width/height keys), so `stride` can be 4K-wide. |
| I5 | DNG / ProRAW metadata preservation | **PARTIAL** | `photo.fileDataRepresentation()` (`:432`) writes the DNG container unmodified (`:439`, `.withoutOverwriting`), so embedded TIFF/EXIF/DNG tags survive in the file. However: `output.availableRawPhotoPixelFormatTypes.first(where: isBayerRAWPixelFormat)` (`:206-208`) selects standard Bayer RAW only — `isAppleProRAWEnabled` and ProRAW pixel formats are never handled. Sidecar (`:440-465`) reads only `photo.metadata[kCGImagePropertyExifDictionary]`; for RAW photos Apple puts authoritative tags in the DNG TIFF/EXIF container, not necessarily in `photo.metadata`, so `actualExposureSeconds`/`actualIsoRatings` can be missing for the primary HDR path. No capture timestamp (`photo.timestamp` / `settings.uniqueID`), thermal state, or motion metadata is recorded, and no DNG parser exists in `core/src/metadata.cpp:154-162` (JPEG/PNG only). |
| I6 | `CMMotionManager` sync | **MISSING** | No `CoreMotion` import (`:1-4`), no `CMMotionManager`, no `startDeviceMotionUpdates`/`startGyroUpdates`, no sample buffer/IMU timebase conversion. `HDRerCore.podspec:18` omits `CoreMotion` from `s.frameworks`. |
| I7 | iOS capture lifecycle & file integrity | **BUGGY** | (1) `frame-\(self.files.count + 1)` naming (`:437`) assumes AVFoundation delivers `didFinishProcessingPhoto` callbacks strictly in bracket order; delegate methods are not guaranteed ordered across internal threads, so bracket indices can be permuted relative to file numbers. (2) On error in any one frame, `completion = nil` and reply error (`:433-435`, `:467-468`) while remaining bracket callbacks hit `guard let reply = self.completion` and silently return; partially written `.dng`/`.json` files are left in the temp folder (Dart `shoot()` does not delete the directory on failure, `pro_camera.dart:557-560`). (3) `channel.setMethodCallHandler` (`:89-137`) and `AVCaptureDevice.requestAccess` completion (`:139-144`) capture `self` strongly; `deinit` (`:146-150`) clears the handler but the permission closure can retain the view until it returns. (4) `captureWidth`/`captureHeight` reported from `CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)` (`:217`, `:232-233`) while `settings.maxPhotoDimensions = output.maxPhotoDimensions` (`:364-366`); reported capture size can be the video format size rather than the actual still resolution. |
| I8 | `ios/HDRer/HDRerApp.swift` capture/IMU surface | **MISSING (by design)** | No capture or IMU code; `Studio` is a project/import/processing controller (`HDRerApp.swift:18-281`), `StudioView` is SwiftUI UI (`:294-460`), and the footer explicitly says `"RAW is not available yet"` (`:437`). It does consume `HDRerBridge.analyze()` (`:140`), which routes to `core/src/analyze.cpp` (no sharpness/gyro). No handoff path from iOS ProCamera to IMU metadata exists. |

### P1 — IMU, ZSL ring buffer, rolling-shutter priors (all platforms)

| # | Requirement | Status | Exact refs & root-cause analysis |
| --- | --- | --- | --- |
| M1 | `Sensor.TYPE_GYROSCOPE` with `SENSOR_DELAY_FASTEST` | **MISSING** | `ProCamera.kt` never obtains `SensorManager` or registers any listener. No Android manifest/sensor-rate code in scope. |
| M2 | `CMMotionManager` angular velocity | **MISSING** | No `CoreMotion` import or manager in `ProCamera.swift`; `HDRerCore.podspec:18` lacks `CoreMotion`. |
| M3 | Lock-free timestamp-keyed ring buffer for rotation priors / rolling-shutter skew | **MISSING** | Neither Kotlin nor Swift contains a ring buffer keyed by sensor/event timestamps for IMU samples. The only ring-like structure is `ImageReader`'s buffer queue and the `images`/`results` `ConcurrentHashMap` pair (`:193-194`, `:667-681`), which are post-trigger metadata-pairing maps, lock-protected by thread confinement, not a lock-free IMU ring. `SENSOR_ROLLING_SHUTTER_SKEW`, `SENSOR_EXPOSURE_TIME`, and gyro integration are never combined to compute per-row motion priors. |
| M4 | ZSL ring buffer (pre-trigger frames eligible for selection) | **MISSING** | `TEMPLATE_PREVIEW` (`:846`) targets only the `TextureView` surface (`:849`); `reader!!.surface` is only added to still requests (`:849`). `waiting` (`:195`) is false until `captureStill()` (`:1008`), and the ImageReader listener discards every frame when `!waiting` (`:674`). Even the YUV analysis stream (`:697-725`) computes only mean luma/16-bin histogram, discarding the frame immediately (`frame.use`). There is **no** persistent, timestamp-indexed pre-trigger frame pool from which a shutter-triggered lucky-imaging selection could choose. |
| M5 | Live horizon/level indicator tied to IMU | **BUGGY** | `app/lib/pro_camera.dart:1472-1495` (`_HorizonLevelPainter`) draws a fixed horizontal line at `size.height / 2` with `shouldRepaint => false`; no accelerometer/gyro input. `_CompositionGrid` (`:1401-1470`) is static overlay art. `onTapDown` (`:1295-1307`) maps a tap's **normalized X only** to near→far focus distance, ignoring Y and face positions. |

### P1 — Dart control/negotiation layer

| # | Requirement | Status | Exact refs & root-cause analysis |
| --- | --- | --- | --- |
| D1 | Capability contract & safe EV planning | **PRESENT** | `camera_capabilities.dart:38-112` strict schema v1 validation; `capture_plan.dart:33-50` (`rawBurstTimes`) matches Camera2 `(ev/step + .5).floor()` quantization (native `ProCamera.kt:279-281` uses `roundToInt()`, equivalent for half-up ties) and rejects collapsed shutter times; `:53-91` validates custom/ISO/focus sequences without silent clamping; `pro_camera.dart:459-500` verifies output count, paths, format, directory and zero length; `:502-518` surfaces `bracketWarnings()` (`capture_plan.dart:140-150`) for AWB/EIS discrepancies. |
| D2 | Temporal proximity to shutter trigger | **BUGGY** | `pro_camera.dart:461-466` sleeps `s.delay` seconds (default **2 s**, choices 0/2/5) *after* `adjust()` and *before* `capture`. This deliberately maximizes the gap between settings lock and shutter, the opposite of ZSL/temporal-proximity selection. No gyro/AE/AF stability history is recorded during the wait, and the only freshness signal (`analysisMeanLuma`/`analysisHistogram`, `ProCamera.kt:689-691`, `ProCamera.swift:379-388`) is never read by the shutter path. |
| D3 | Motion/rolling-shutter/IMU UI or capability fields | **MISSING** | `CameraSettings` (`pro_camera.dart:19-34`), `CameraCapabilities` (`camera_capabilities.dart:5-35`), and `CameraSessionProfile` (`:116-137`) contain no gyro, motion, ZSL, face-ROI or rolling-shutter fields; `raw_formats.dart:1-7` is only a filename extension hint. |

### P2 — Reference frame selection / lucky imaging / spatio-temporal gating

| # | Requirement | Status | Exact refs & root-cause analysis |
| --- | --- | --- | --- |
| P2-1 | `CONTROL_AF_STATE` gating | **PARTIAL** | `ProCamera.kt:974-980` gates RAW burst start on `CONTROL_AF_STATE_FOCUSED_LOCKED` (or fails on `NOT_FOCUSED_LOCKED`) when `useAf` and `minFocus > 0f`; post-capture `focusMatches()` verifies focus brackets (`:1067`). No AF gate for JPEG bursts, no `LENS_STATE_STATIONARY` for RAW bursts, and no per-frame AF-state rejection (sidecar `afState` at `:1131` is informational only; `bracketWarnings()` in `capture_plan.dart:140-150` ignores it). |
| P2-2 | `CONTROL_AE_STATE` gating | **MISSING** | Burst requests force `CONTROL_AE_MODE_OFF` (`ProCamera.kt:858`), but `CONTROL_AE_STATE` is never read to confirm convergence before locking or to reject frames; `CONTROL_AE_PRECAPTURE_TRIGGER`/`CONTROL_AE_STATE_CONVERGED` are unused. Single-shot `autoExposure` (`:855-857`) submits `capture()` after a 0/2/5 s timer with no AE-convergence gate. iOS `configure()` sets `.continuousAutoExposure` and immediately calls `capturePhoto()` (`:299-302`, `:376`) with no convergence wait. |
| P2-3 | Shutter-duration / motion-blur gating | **MISSING** | Exposure planning (`capture_plan.dart:33-108`, `ProCamera.kt:275-289`) considers only sensor range and EV spacing. No maximum handheld shutter threshold, no gyro-integrated angular blur bound (`ω × t_exp`), no rejection or re-capture of motion-blurred frames. `SENSOR_EXPOSURE_TIME` is written to sidecars (`:1134`) but never used for gating in native or Dart. |
| P2-4 | Peak gyro gating / spatio-temporal gating | **MISSING** | No gyro samples exist; no peak-ω, angular-acceleration, or temporal-window gate before/after shutter. `prepareBurst()` (`:955-1009`) waits only for AF/AWB/OIS states; `shoot()` waits only a wall-clock timer (`pro_camera.dart:461-466`). |
| P2-5 | Bayer-phase-safe brightness-normalized sharpness (Tenengrad/Laplacian / mean²) | **MISSING** | `core/src/analyze.cpp:75-186` contains no sharpness metric (only byte hash `:95-100`, duplicate check `:98`, `near_identity()` homography check `:65-73`, grouping `:137-149`, exposure-schedule suggestion `:153-180`). The real reference selector is **`core/src/project.cpp:327-345`**: resizes to ≤900 px, BGR→gray, computes `usable = fraction(12 < gray < 243)`, applies `cv::createCLAHE(2., 8x8)` **per view**, Gaussian blur, `cv::Laplacian(..., CV_32F)`, returns `log1p(stddev²) * usable`; then `register_all()` picks the top-3 by score (`:346-356`). Defects: (a) CLAHE is independent per-view tone mapping before the HDR stitch (violates `AGENTS.md`); (b) no division by `mean²` (or local contrast normalization) so mid/high-exposure frames are biased as "sharper"; (c) Laplacian on decoded RGB, not Bayer-phase-aligned CFA/luma — no phase-safe pairing across EV steps; (d) no Tenengrad/Sobel gradient energy; (e) no alignment residual or deghost-aware score; (f) codec is JPEG/PNG/libraw half-size proxy (`analyze.cpp:39`, `project.cpp:327-336`), never raw full-res scene-linear data. For RAW project input `register_all()` delegates to `register_raw()` (`project.cpp:331`), bypassing this scorer entirely. |
| P2-6 | Temporal proximity to shutter trigger | **MISSING** | No pre-shutter motion timeline; `pro_camera.dart:461-466` adds a fixed 2 s delay; `ProCamera.kt:1049` posts frames to I/O with no recency ranking. |
| P2-7 | Center / face ROI weighting | **MISSING** | No `STATISTICS_FACES` request/result in `ProCamera.kt`, no `AVCaptureMetadataOutput` face detection in `ProCamera.swift`, no ROI mask in `core/src/analyze.cpp` or `core/src/project.cpp:327-345` (`cv::meanStdDev` over the whole image). `_CompositionGrid` center crosshair (`pro_camera.dart:1459-1465`) is a visual guide only. |

---

## (c) Top critical bugs and memory hazards (ranked)

1. **C1 — RAW ImageReader buffer under-provisioning + no fast drain (OOM / dropped frames).** `ProCamera.kt:203,667`: `maxImages = maxFrames + 2 = 9 < burstSize + 4 = 11`. Combined with A7 (no `<2ms` memcpy/close; `Image` retained through `DngCreator.writeImage` + `fd.sync()` at `:1104-1108`) and full-resolution RAW allocation (`:655,668`), a 7-frame burst on a 50 MP sensor can hold ~9 × 50–100 MB of GraphicBuffers plus DngCreator scratch, easily triggering `onCaptureBufferLost` (`:1015`), timeout (`:212`), or native OOM (`catch (_: OutOfMemoryError)` at `:1064` acknowledges this). Fix: `maxImages >= burstSize + 4`, pre-aligned native scratch, immediate `memcpy` + `image.close()` in the ImageReader callback, DNG encoding from the copied buffer on `io`.

2. **C2 — `analysisReader` listener never detached before `close()` (native buffer leak / use-after-close).** `ProCamera.kt:697` attaches a listener; `onConfigureFailed` retry calls `analysisReader?.close()` at `:755` and `shutdown()` closes `retiredAnalysis` at `:589` without ever calling `setOnImageAvailableListener(null, null)` (only the main `reader` is detached, at `:562`). A queued `acquireLatestImage()` can race with `close()`; the `runCatching` at `:755` can swallow `IllegalStateException` and leave an acquired buffer unclosed. Fix: detach listener on `worker`, drain/quit before `close()`, then close on `io`.

3. **C3 — No ZSL ring buffer and no IMU at all (Pillar 1 core requirement not implemented).** `ProCamera.kt:674` drops every image when `!waiting`; `:846` uses `TEMPLATE_PREVIEW`/`TEMPLATE_STILL_CAPTURE` only; no `Sensor.TYPE_GYROSCOPE`; `ProCamera.swift` has no `CMMotionManager` and `HDRerCore.podspec:18` omits `CoreMotion`. Lucky-imaging / motion-gated selection is impossible; the 2 s countdown (`pro_camera.dart:461-466`) actively worsens temporal proximity.

4. **C4 — P2 reference selection uses per-view CLAHE and unnormalized Laplacian (breaks HDR linearity + exposure bias).** `core/src/project.cpp:327-345`; `core/src/analyze.cpp` has no scorer. CLAHE before a true HDR stitch is explicitly prohibited by `AGENTS.md`; missing `mean²` normalization biases selection toward brighter frames; no Bayer-phase safety, no gyro/ROI/AF/AE gating.

5. **C5 — JPEG row-stride padding not stripped + absolute `ByteBuffer` indexing.** `ProCamera.kt:1104-1106` writes `image.planes[0].buffer` directly; `:740` uses `buffer.get(y * rowStride + x * pixelStride)` ignoring `buffer.position()`. Any padded plane yields corrupt JPEG or wrong luma telemetry.

6. **C6 — Missing guaranteed stream-combination enforcement.** `ProCamera.kt:655-663,748-760,802`: no `INFO_SUPPORTED_HARDWARE_LEVEL` / `SCALER_MANDATORY_STREAM_COMBINATIONS` check; 1920×1080 PRIV can exceed the `PREVIEW` cap on ≤720p displays; no retry with reduced RAW/PRIV size, only removal of the YUV analysis stream.

7. **C7 — Physical-lens metadata mismatch & missing timestamp on physical results.** `ProCamera.kt:628-650,825-838,1017-1024,1097-1101,1131-1144`: sidecar `actual*` fields are read from the logical `TotalCaptureResult` rather than `resultForActiveCamera(data)`; `SENSOR_TIMESTAMP` required on the physical `CaptureResult` (`:1022`) may be absent, causing false capture failures.

8. **C8 — iOS cross-bracket OIS disabled, ProRAW unsupported, sparse metadata.** `ProCamera.swift:206-208,242,283,353-376,449-462`: `isLensStabilizationEnabled` never set (zero motion compensation across the bracket), OIS hard-rejected, ProRAW not enabled, `photo.metadata` EXIF may be empty for DNG, no `photo.timestamp` or motion sidecar.

9. **C9 — iOS out-of-order bracket naming & partial-capture file leaks.** `ProCamera.swift:430-469`: `frame-\(files.count + 1)` assumes ordered delegate delivery; error on one photo aborts the reply but leaves already-written files in the Dart-created temp directory (`pro_camera.dart:557-560` never deletes on failure). Strong-`self` capture in permission callback (`:139-144`) can retain a disposed view.

10. **C10 — Optional sensor/motion metadata keys never harvested.** `ProCamera.kt:770-792,1125-1155`: `SENSOR_ROLLING_SHUTTER_SKEW`, `SENSOR_NOISE_PROFILE`, `SENSOR_DYNAMIC_BLACK_LEVEL`, `STATISTICS_LENS_SHADING_CORRECTION_MAP`, `STATISTICS_FACES` absent. `core/src/metadata.cpp:154-162` parses JPEG/PNG only — no DNG TIFF/EXIF or Camera2 sensor-profile ingestion. `analyze.cpp:80-123` additionally holds all ≤24 input files' bytes + decoded proxies in RAM simultaneously (`std::vector<uint8_t> bytes` per input plus `cv::Mat proxy`, only freeing `bytes` on the RAW-hit path at `:104`).

11. **C11 — AF focus drift between burst lock and first exposure.** `ProCamera.kt:955-1009`: `prepareBurst()` gates on `CONTROL_AF_STATE_FOCUSED_LOCKED` but never copies `LENS_FOCUS_DISTANCE` and switches to `CONTROL_AF_MODE_OFF` before `stopRepeating()` + `captureBurst()`; no `LENS_STATE_STATIONARY` verification for the RAW burst.

12. **C12 — Analysis stream exposure starvation.** `ProCamera.kt:910-914` and `:941-943` set preview exposure to `shutter.coerceAtMost(100ms)` — with a 1/1000 s manual shutter, preview/YUV analysis is 1 ms and nearly black, making `analysisMeanLuma` (`:689`) useless for pre-shutter gating.

---

## (d) Concrete Kotlin / Swift modernization sketches

The sketches below are **illustrative patches**, not applied changes. They show the minimum viable architecture to satisfy P1 (ZSL + gyro ring + fast drain + guaranteed combos) and P2 (pre-shutter + Bayer-phase-safe selection).

### D1 — Kotlin: lock-free timestamp-keyed gyro ring + ZSL frame pool

```kotlin
// Lock-free single-producer / single-consumer ring: producer = SensorEventListener
// callback (SensorManager on its own looper), consumer = camera worker thread.
// Each slot is immutable value + monotonic nanos since boot (elapsedRealtimeNanos).
private data class GyroSample(
    val timeNs: Long, val x: Float, val y: Float, val z: Float,
    val temperatureC: Float = 0f
)

private class GyroRing(private val capacity: Int = 1024) {
    @Volatile private var head = 0L          // producer writes
    @Volatile private var tail = 0L          // consumer reads
    private val slots = Array(capacity) {
        GyroSample(0L, 0f, 0f, 0f)          // immutable -> publication via Volatile head
    }
    fun publish(s: GyroSample) {
        val h = head
        slots[(h % capacity).toInt()] = s
        if (h - tail >= capacity) return      // drop newest; tail stays consumer-owned
        head = h + 1                         // release store
    }
    fun windowBetween(startNs: Long, endNs: Long): List<GyroSample> {
        val out = ArrayList<GyroSample>(64)
        var t = tail
        val h = head
        while (t < h) {
            val s = slots[(t % capacity).toInt()]
            if (s.timeNs in startNs..endNs) out.add(s)
            if (s.timeNs > endNs) break
            t++
        }
        tail = t                             // consumer-only store
        return out
    }
    fun peakOmega(startNs: Long, endNs: Long): Double =
        windowBetween(startNs, endNs).maxOfOrNull { s ->
            kotlin.math.sqrt((s.x*s.x + s.y*s.y + s.z*s.z).toDouble())
        } ?: 0.0
}

private fun registerGyro(context: Context) {
    val sensorManager = requireNotNull(context.getSystemService(SensorManager::class.java))
    val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE) ?: return
    sensorManager.registerListener(object : SensorEventListener {
        override fun onSensorChanged(e: SensorEvent) {
            if (e.sensor.type != Sensor.TYPE_GYROSCOPE) return
            gyroRing.publish(GyroSample(e.timestamp, e.values[0], e.values[1], e.values[2]))
        }
        override fun onAccuracyChanged(s: Sensor, accuracy: Int) = Unit
    }, gyro, SensorManager.SENSOR_DELAY_FASTEST, worker)
}
```

### D2 — Kotlin: guaranteed-combination selection, `maxImages >= burst+4`, `<2ms` drain, ZSL ring

```kotlin
// Replace ProCamera.kt:655-668, 748-760, 802 with a certified-configuration search.
private data class StreamPlan(
    val captureSize: Size, val previewSize: Size, val analysisSize: Size?,
    val guaranteed: Boolean
)

private fun planStreams(map: StreamConfigurationMap): List<StreamPlan> {
    val level = info.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL)
    val rawSizes = map.getOutputSizes(captureFormat).sortedByDescending { it.width.toLong()*it.height }
    val privSizes = map.getOutputSizes(SurfaceTexture::class.java).sortedByDescending { it.width.toLong()*it.height }
    val yuvSizes = (map.getOutputSizes(ImageFormat.YUV_420_888) ?: emptyArray())
        .sortedByDescending { it.width.toLong()*it.height }
    val display = activity.windowManager.defaultDisplay
    val metrics = DisplayMetrics().also { display.getRealMetrics(it) }
    val previewCap = minOf(maxOf(metrics.widthPixels, metrics.heightPixels), 1920) // PREVIEW bound
    val candidates = ArrayList<StreamPlan>()
    for (raw in rawSizes) for (priv in privSizes) {
        if (priv.width > previewCap || priv.height > 1080) continue
        // Guaranteed RAW row on LIMITED/FULL: PRIV PREVIEW + RAW MAXIMUM (2 streams),
        // and PRIV PREVIEW + YUV PREVIEW + RAW MAXIMUM (3 streams).
        val guaranteed2 = CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW in
            (info.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()) &&
            raw == rawSizes.first() && priv.width * priv.height <= previewCap * 1080
        if (guaranteed2) candidates.add(StreamPlan(raw, priv, null, true))
        for (yuv in yuvSizes) {
            if (yuv.width <= 640 && yuv.height <= 480 && guaranteed2)
                candidates.add(StreamPlan(raw, priv, yuv, true))
        }
    }
    // On API 30+, cross-check SCALER_MANDATORY_STREAM_COMBINATIONS before use.
    if (Build.VERSION.SDK_INT >= 30) {
        val mandatory = info.get(CameraCharacteristics.SCALER_MANDATORY_STREAM_COMBINATIONS)
            ?: emptyList<MandatoryStreamCombination>()
        candidates.sortWith(compareByDescending<StreamPlan> { it.guaranteed && mandatory.any { m ->
            m.streams.all { s -> (s.format == captureFormat && s.size == it.captureSize) ||
                (s.format == ImageFormat.PRIVATE && s.size == it.previewSize) }
        }}.thenByDescending { it.captureSize.width.toLong() * it.captureSize.height })
    }
    return candidates
}

// maxImages >= burstSize + 4; every acquired Image is drained into pre-aligned
// native memory immediately and closed in the callback (<2 ms typical).
private fun installDrainingReader(size: Size, burstSize: Int) {
    val buffers = burstSize + 4                       // was maxFrames + 2
    reader = ImageReader.newInstance(size.width, size.height, captureFormat, buffers)
    reader!!.setOnImageAvailableListener({ source ->
        var image: Image? = null
        try {
            image = source.acquireNextImage() ?: return@setOnImageAvailableListener
            val ts = image.timestamp
            val plane = image.planes[0]
            val dst = acquireNativeBuffer(size.width, size.height, plane.rowStride) // aligned scratch
            // memcpy row-by-row, stripping rowStride padding, then release immediately.
            copyPlaneStrippingPadding(plane.buffer, plane.rowStride, plane.pixelStride,
                size.width, size.height, dst)
            image.close(); image = null
            framePool[ts] = dst                       // caller-owned native memory
            match(ts)
        } catch (e: Exception) { fail(e.message ?: "Frame drain failed.") }
        finally { image?.close() }
    }, worker)
}
```

### D3 — Kotlin: pre-shutter gyro/AF/AE gate + Bayer-phase-safe sharpness prior

```kotlin
// Gate before captureBurst: AF locked + stationary, AE converged (or manual),
// peak gyro below motion budget derived from the longest exposure, and a
// ZSL candidate with maximal phase-safe sharpness within 120 ms of trigger.
private fun shutterBudgetOmega(): Double {
    val maxExpS = sequence.maxOrNull()!! / 1e9
    return 0.012 / maxExpS                            // <=0.012 rad (~0.7 deg) angular smear
}

private fun readyToShutter(nowNs: Long, data: CaptureResult): Boolean {
    val af = data.get(CaptureResult.CONTROL_AF_STATE)
    val ae = data.get(CaptureResult.CONTROL_AE_STATE)
    val afOk = focus != null ||
        (af == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED &&
         data.get(CaptureResult.LENS_STATE) == CaptureResult.LENS_STATE_STATIONARY)
    val aeOk = autoExposure ||
        ae == CaptureResult.CONTROL_AE_STATE_CONVERGED ||
        ae == CaptureResult.CONTROL_AE_STATE_LOCKED
    val windowStart = nowNs - 250_000_000L
    val gyroOk = gyroRing.peakOmega(windowStart, nowNs) <= shutterBudgetOmega()
    return afOk && aeOk && gyroOk && oisMatches(data)
}

// Bayer-phase-safe, brightness-normalized Laplacian energy on a CFA-aligned
// green-channel proxy (G at even/odd rows fixed per frame), center+face weighted.
private fun phaseSafeSharpness(plane: NativeBuffer, w: Int, h: Int, mean: Double,
                               faceRects: List<Rect>): Double {
    val invMean2 = 1.0 / maxOf(1.0, mean * mean)      // brightness normalization
    var sum = 0.0; var weightSum = 0.0
    for (y in 4 until h - 4 step 2) for (x in 4 until w - 4 step 2) {
        // Sample G pixels with identical Bayer phase ((y & 1), (x & 1)) for every frame.
        val lap = -4.0 * plane.g(x, y) + plane.g(x-2, y) + plane.g(x+2, y) +
                           plane.g(x, y-2) + plane.g(x, y+2)
        val roi = when {
            faceRects.any { it.contains(x, y) } -> 2.0
            abs(x - w/2) < w/4 && abs(y - h/2) < h/4 -> 1.5
            else -> 1.0
        }
        sum += roi * lap * lap
        weightSum += roi
    }
    return (sum / maxOf(1.0, weightSum)) * invMean2
}

// Capture sidecar additions: SENSOR_ROLLING_SHUTTER_SKEW, SENSOR_NOISE_PROFILE,
// SENSOR_DYNAMIC_BLACK_LEVEL, STATISTICS_LENS_SHADING_CORRECTION_MAP,
// STATISTICS_FACES, plus peak/p95 gyro over [shutter - 250ms, shutter + readout].
private fun enrichSidecar(record: JSONObject, data: CaptureResult, nowNs: Long) {
    record.put("rollingShutterSkewNs", data.get(CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW))
    record.put("noiseProfile", data.get(CaptureResult.SENSOR_NOISE_PROFILE)?.toList())
    record.put("dynamicBlackLevel", data.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)?.toList())
    record.put("lensShadingMap", data.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP))
    record.put("faces", data.get(CaptureResult.STATISTICS_FACES)?.map { it.bounds.flattenToString() })
    val samples = gyroRing.windowBetween(nowNs - 250_000_000L, nowNs + 100_000_000L)
    record.put("gyroPeakRadS", samples.maxOfOrNull {
        kotlin.math.sqrt(it.x*it.x + it.y*it.y + it.z*it.z) } ?: 0.0)
    record.put("aeState", data.get(CaptureResult.CONTROL_AE_STATE))
}
```

### D4 — Swift: cross-bracket OIS, ProRAW/DNG metadata, synchronized IMU ring

```swift
import CoreMotion                    // also add 'CoreMotion' to HDRerCore.podspec s.frameworks

private final class GyroRing {
    private let capacity = 1024
    private var samples: [CMGyroData] = []
    private let lock = NSLock()      // Swift exclusivity makes a true lock-free SPSC ring
                                     // awkward; NSLock on a small ring is bounded and safe.
    func append(_ g: CMGyroData) {
        lock.lock(); defer { lock.unlock() }
        if samples.count >= capacity { samples.removeFirst(capacity / 4) }
        samples.append(g)
    }
    func peakOmega(from start: TimeInterval, to end: TimeInterval) -> Double {
        lock.lock(); defer { lock.unlock() }
        return samples.filter { $0.timestamp >= start && $0.timestamp <= end }
            .map { sqrt($0.rotationRate.x*$0.rotationRate.x +
                        $0.rotationRate.y*$0.rotationRate.y +
                        $0.rotationRate.z*$0.rotationRate.z) }
            .max() ?? 0
    }
}

private let motion = CMMotionManager()
private let gyroRing = GyroRing()
private func startMotionSync() {
    guard motion.isGyroAvailable else { return }
    motion.gyroUpdateInterval = 1.0 / 200
    motion.startGyroUpdates(to: analysisQueue) { [weak self] data, _ in
        guard let data else { return }
        self?.gyroRing.append(data)
    }
}

// In configure(), after constructing AVCapturePhotoBracketSettings:
if let bracketSettings = settings as? AVCapturePhotoBracketSettings,
   output.isLensStabilizationDuringBracketedCaptureSupported {
    bracketSettings.isLensStabilizationEnabled = true   // cross-bracket OIS
}
// Non-bracket RAW/JPEG: disable digital stabilization to keep identical crops.
if settings is AVCapturePhotoSettings,
   !(settings is AVCapturePhotoBracketSettings) {
    settings.isAutoStillImageStabilizationEnabled = false
}
// Opt into ProRAW when available and requested; never silently degrade.
if captureFormat == "dng", output.isAppleProRAWEnabled == false,
   output.availableRawPhotoPixelFormatTypes.contains(where: {
       AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
   }) {
    output.isAppleProRAWEnabled = true
}

// In didFinishProcessingPhoto, key by the bracket settings object, not append order:
let slot = (photo.resolvedSettings as? AVCapturePhotoBracketSettings)?
    .bracketedSettings.firstIndex(where: { $0 === ... }) ?? self.files.count
let url = dest.appendingPathComponent(String(format: "frame-%d.dng", slot + 1))
var record: [String: Any] = [
    "schema": 1, "file": url.lastPathComponent,
    "photoTimestampSeconds": photo.timestamp.seconds,
    "uniqueID": photo.resolvedSettings.uniqueID,
    "gyroPeakRadS": gyroRing.peakOmega(from: photo.timestamp.seconds - 0.25,
                                       to: photo.timestamp.seconds + 0.10)
]
// For DNG, prefer TIFF/EXIF parsed from the DNG container over photo.metadata.
if let tiff = photo.metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
    record["tiffMake"] = tiff[kCGImagePropertyTIFFMake as String]
    record["tiffModel"] = tiff[kCGImagePropertyTIFFModel as String]
}
```

### D5 — Swift: `AVCaptureDataOutputSynchronizer` for sample-accurate frames + IMU

```swift
private let synchronizer = AVCaptureDataOutputSynchronizer(
    dataOutputs: [analysisOutput])               // add metadata/motion outputs as available
private let syncQueue = DispatchQueue(label: "hdrer.camera.sync", qos: .userInitiated)

// Replace ProCamera.swift:192-196 with synchronizer delegation:
synchronizer.setDelegate(self, queue: syncQueue)

func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                            didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection) {
    guard let synced = synchronizedDataCollection.synchronizedData(for: analysisOutput)
            as? AVCaptureSynchronizedSampleBufferData else { return }
    let sample = synced.sampleBuffer                 // use CMSampleBufferGetPresentationTimeStamp
    let hostTime = CMSampleBufferGetPresentationTimeStamp(sample).seconds
    // Compare against CMMotionManager timestamps converted via
    // CAHostTimeBase / mach_absolute_time for rolling-shutter priors.
    _ = hostTime
}
```

---

## Verification gaps / recommended follow-up

* No device-yet measurement of peak memory or elapsed time for the 7-frame RAW burst on Android hardware (`AGENTS.md` requires real Android hardware numbers before claiming Termux compatibility/performance).
* No automated tests exist for Camera2 timestamp pairing, `ImageReader` backpressure, iOS bracket ordering, gyro ring behavior, or Bayer-phase-safe sharpness (`tests/test_analyze.py` covers only pure Python grouping; `tests/test_metadata.py` covers only Python EXIF inventory).
* `app/platform/android/ProCamera.kt` and `app/android/app/src/main/kotlin/com/hdrer/hdrer_studio/MainActivity.kt` must remain byte-identical; any native fix must be applied to both or generated from one source of truth.
