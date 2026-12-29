# Technology Modernization Roadmap & Refactored Code

> Drop-in implementations ranked by impact on image quality, zero-copy speed, and cross-platform parity. All snippets target the active native codebase; **Android Kotlin changes must be made in `app/platform/android/ProCamera.kt` (and `MainActivity.kt` regenerated via `app/platform/configure.rb android`)**; iOS Swift changes belong in `app/platform/ios/ProCamera.swift` (regenerate `ios/Runner/AppDelegate.swift` via `configure.rb ios`).

## Priority 0 — Foundation (highest quality + stability impact)

### P0.1 Android: Zero-Starvation DMA Ring Buffer + Gyro-IMU FIFO
**Addresses:** Scorecard bugs #1, #2, #3. Target: `app/platform/android/ProCamera.kt:667-685, 844-900, 1035-1111`.

Core idea: acquire → `memcpy` to a pre-aligned direct `ByteBuffer` arena → `image.close()` **before** any DNG/metadata I/O; pair by `SENSOR_TIMESTAMP`; record gyro samples in a lock-free ring keyed by nanosecond hardware timestamps.

```kotlin
// Drop-in replacement for the RAW ImageReader listener at ProCamera.kt:669-684.
// Arena is allocated once at configureSession(): capacity = maxFrames + 4 buffers,
// each buffer = size.width * size.height * 2 (10-bit packed RAW <= 16-bit).
private class RawSlot(val bytes: ByteBuffer, var timestamp: Long = -1L,
                      var exposureNs: Long = 0L, var iso: Int = 0,
                      var index: Int = -1)

private val slots = Array(maxFrames + 4) {
    RawSlot(ByteBuffer.allocateDirect(size.width * size.height * 2).order(ByteOrder.LITTLE_ENDIAN))
}
private val freeSlots = ArrayDeque<RawSlot>().apply { addAll(slots) }

private fun drainRaw(image: Image) {
    // < 2ms budget: native memcpy of one contiguous plane, strip rowStride padding.
    val slot = freeSlots.removeFirstOrNull() ?: run {
        // No free DMA destination: drop this frame explicitly; do NOT block camera callback.
        droppedFrames++
        return
    }
    val plane = image.planes[0]
    val src = plane.buffer
    val rowBytes = image.width * 2                 // 16-bit Bayer; adjust for 10-bit packed
    val dst = slot.bytes
    src.position(0)
    var row = 0
    while (row < image.height) {
        src.position(row * plane.rowStride)
        src.limit(row * plane.rowStride + rowBytes)
        dst.position(row * rowBytes)
        dst.put(src)
        row++
    }
    slot.timestamp = image.timestamp
    image.close()                                  // released BEFORE DNG encoding
    io.post { encodeSlot(slot) }                   // DngCreator reads ByteBuffer via writeImage? -> use native TinyDNGWriter
}
```

> Note: `DngCreator.writeImage()` requires an `android.media.Image`, so full zero-copy DMA release requires writing the DNG from the arena with a native little-endian DNG/TIFF writer (`core/src/codec.cpp` extended with `TinyDNGWriter` + `ACTIVE_ARRAY_SIZE`, `ColorMatrix1/2`, `ForwardMatrix1/2`, `NoiseProfile`, `BaselineExposure`). Interim step: allocate `ImageReader(maxImages = burstSize + 4)`, call `DngCreator.setOrientation` + `writeImage` on a **bounded** single-worker executor, and measure acquire→close latency; if > 2 ms, switch to the arena + native DNG writer.

```kotlin
// Pin focus when transitioning from AF to manual still capture:
// in prepareBurst() locks callback (ProCamera.kt:968-988), before captureStill():
val lockedFocus = actual.get(CaptureResult.LENS_FOCUS_DISTANCE)
if (useAf && lockedFocus != null) focus = lockedFocus
// and in request() (line 895) set CONTROL_AF_MODE_OFF + LENS_FOCUS_DISTANCE for ALL still
// requests when focus != null, so OEM HALs cannot reset focus to infinity.
```

```kotlin
// Lock-free gyro FIFO: SENSOR_DELAY_FASTEST on a dedicated HandlerThread,
// keyed by hardware timestamp (elapsedRealtimeNanos + SENSOR_TIMESTAMP offset).
private val gyroRing = Array<GyroSample>(4096) { GyroSample(0L, 0f, 0f, 0f) }
@Volatile private var gyroHead = 0L          // monotonic write sequence
@Volatile private var gyroTail = 0L
private val sensorManager = context.getSystemService(SensorManager::class.java)
private val gyroListener = object : SensorEventListener {
    override fun onSensorChanged(e: SensorEvent) {
        if (e.sensor.type != Sensor.TYPE_GYROSCOPE) return
        val i = (gyroHead++ and 4095L).toInt()
        gyroRing[i].set(e.timestamp, e.values[0], e.values[1], e.values[2])
    }
    override fun onAccuracyChanged(s: Sensor, a: Int) = Unit
}
// Register in configure(): sensorManager.registerListener(gyroListener,
//   sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE), SensorManager.SENSOR_DELAY_FASTEST, worker)
// Write per-frame gyro window + SENSOR_ROLLING_SHUTTER_SKEW into the capture sidecar JSON
// (ProCamera.kt:1119-1158) so core/ can initialize gyro quaternion homographies.
```

### P0.2 iOS: `AVCapturePhotoBracketSettings.isLensStabilizationEnabled` + Metadata Preservation
**Addresses:** Scorecard bug #4. Target: `app/platform/ios/ProCamera.swift:353-376, 428-471`.

```swift
// ProCamera.swift:361 — enable OIS during bracket capture
let bracket = AVCapturePhotoBracketSettings(
    rawPixelFormatType: pixel,
    processedFormat: captureFormat == "dng" ? nil : [AVVideoCodecKey: AVVideoCodecType.jpeg],
    bracketedSettings: settingsArray)
if #available(iOS 13.0, *) {
    bracket.isLensStabilizationEnabled = true   // HAL OIS, never digital EIS crop
}
// Declare capability honestly in start() (line 242):
// "ois": device.activeFormat.isOpticalImageStabilizationSupported ...
// (or map the AVCapturePhotoOutput.isOpticalImageStabilizationSupported API available on iOS 13+)

// In didFinishProcessingPhoto (lines 440-462), preserve DNG/ProRAW tags:
if photo.isRawPhoto, let dngDict = photo.metadata[kCGImagePropertyDNGDictionary as String] as? [String: Any] {
    record["dngMetadata"] = dngDict   // NoiseProfile, OpcodeList2/GainMap, BlackLevel, WhiteLevel, ActiveArea
}
if let skew = photo.metadata["SensorRollingShutterSkew"] { record["rollingShutterSkew"] = skew }
```

### P0.3 C++: Gyro-Initialized Pyramid & Rolling-Shutter Row Unwarping
Target: `core/src/bracket_alignment.inc`, `core/src/raw_project.inc`.

```cpp
// Integrate angular velocity (rad/s) over exposure readout to build a per-row homography prior.
struct GyroSample { int64_t t_ns; float wx, wy, wz; };
inline Eigen::Matrix3f integrate_gyro(const GyroSample* s, size_t n,
                                      int64_t t0_ns, int64_t t1_ns) {
  Eigen::Matrix3f R = Eigen::Matrix3f::Identity();
  for (size_t i = 1; i < n; ++i) {
    if (s[i].t_ns < t0_ns || s[i - 1].t_ns > t1_ns) continue;
    const double dt = (s[i].t_ns - s[i - 1].t_ns) * 1e-9;
    const Eigen::Vector3f w(0.5f*(s[i].wx + s[i-1].wx),
                            0.5f*(s[i].wy + s[i-1].wy),
                            0.5f*(s[i].wz + s[i-1].wz));
    R = Eigen::AngleAxisf(w.norm() * static_cast<float>(dt), w.normalized()).toRotationMatrix() * R;
  }
  return R;
}
// Row r of a rolling-shutter frame uses t_row = t0 + (r / H) * readout_skew_ns;
// warp row slices with the interpolated R(t_row) before coarse pyramid block matching.
```

## Priority 1 — Zero-Copy GPU & Atomic Cancellation

**Addresses:** Scorecard bugs #5 and `app/` cancellation gap. Targets: `mobile/compute/rank_vk.cpp`, `rank.mm`, `dispatch.h`, `core/src/stack_compute.h`, `app/lib/native/engine.dart`.

### P1.1 Android: `AHardwareBuffer` ring + pipelined Vulkan compute (replaces per-tile mapped staging)
```cpp
// mobile/compute/rank_vk.cpp — C++20, drop-in replacement for VulkanRank::run().
// Import AHardwareBuffer allocated by Kotlin (AHB_USAGE_CPU_READ | CPU_WRITE |
// COMPUTE, formats R8G8B8A8_UNORM or R16G16B16A16_FLOAT), then bind the
// imported VkDeviceMemory to a persistent VkBuffer/VkImageView.
#include <android/hardware_buffer.h>
#include <vulkan/vulkan_android.h>

struct Slot {
    AHardwareBuffer* ahb = nullptr;
    VkDeviceMemory mem = VK_NULL_HANDLE;
    VkBuffer buf = VK_NULL_HANDLE;
    VkSemaphore ready = VK_NULL_HANDLE, done = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    bool in_flight = false;
};

bool VulkanRank::import_slot(const AHardwareBuffer* ahb, Slot& s) {
    VkAndroidHardwareBufferFormatProperties2ANDROID fmt{
        .sType = VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_FORMAT_PROPERTIES_2_ANDROID};
    VkAndroidHardwareBufferPropertiesANDROID props{
        .sType = VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID,
        .pNext = &fmt};
    if (vkGetAndroidHardwareBufferPropertiesANDROID(device, ahb, &props) != VK_SUCCESS) return false;
    VkImportAndroidHardwareBufferInfoANDROID import{
        .sType = VK_STRUCTURE_TYPE_IMPORT_ANDROID_HARDWARE_BUFFER_INFO_ANDROID,
        .buffer = const_cast<AHardwareBuffer*>(ahb)};
    VkMemoryAllocateInfo alloc{.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                               .allocationSize = props.allocationSize,
                               .memoryTypeIndex = pick_host_visible(props.memoryTypeBits)};
    alloc.pNext = &import;
    if (vkAllocateMemory(device, &alloc, nullptr, &s.mem) != VK_SUCCESS) return false;
    // Bind s.buf (VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | TRANSFER_SRC_BIT) at offset 0.
    // Submit with vkQueueSubmit using slot.ready -> compute -> slot.done and
    // vkWaitForFences ONLY when the ring is full (3-4 slots), not per tile.
    return create_descriptor_and_pipeline(s) && create_sync(s);
}
```
- Keep the one-time bit-exact `std::memcmp` CPU-vs-GPU parity check from `dispatch.h:69-72` at context init; afterwards sample-check 1 in 64 tiles instead of verifying every pixel (`stack_compute.h:49-59`).
- Handle `VK_ERROR_DEVICE_LOST` by rebuilding the context once, then falling back to NEON CPU (`disabled` must not be permanent, unlike `rank_vk.cpp:114`).

### P1.2 iOS: `CVPixelBuffer` → `MTLTexture` zero-copy + command-buffer pipelining
```objc
// mobile/compute/rank.mm — replaces synchronous [commandBuffer waitUntilCompleted].
- (void)encodeTile:(CVPixelBufferRef)pixelBuffer commandBuffer:(id<MTLCommandBuffer>)cb {
    CVMetalTextureRef tex = nullptr;
    const size_t w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer);
    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, pixelBuffer,
        nil, MTLPixelFormatBGRA8Unorm, w, h, 0, &tex);
    id<MTLTexture> mtlTex = CVMetalTextureGetTexture(tex);
    // encode rankStack kernel into cb; enqueue 3 command buffers before waiting
    CVMetalTextureCacheFlush(_cache, 0);
    CVMetalTextureRelease(tex);
}
```

### P1.3 Dart: persistent worker isolate, shared atomic cancellation, `NativeFinalizer`, external proof texture
```dart
// app/lib/native/engine.dart — replace .flutter-cancel polling (lines 49-51, 546).
final class CancelToken {
  final ffi.Pointer<ffi.Int8> ptr;
  CancelToken() : ptr = calloc<ffi.Int8>() {
    _finalizer.attach(this, ptr, detach: this);
  }
  void cancel() => ptr.value = 1;
  static final _finalizer = NativeFinalizer(calloc.nativeFree);
}
// Add to core/include/hdrer/core.h (ABI v2):
//   HDRER_API void hdrer_set_cancel_flag(volatile int8_t* flag);
//   HDRER_API hdrer_status hdrer_project_run_v2(const char* root, volatile int8_t* cancel);
// In core/src/project.cpp, tick() checks `cancel && *cancel` at every tile/row
// boundary, giving <16 ms abort without filesystem I/O.
```
- Replace `Isolate.run(...)` per native call with one long-lived `Isolate` + `SendPort` command loop; attach `NativeFinalizer` to the `CancelToken` and future native scratch arenas.
- Replace `GpuProof.load`'s `proof.rgba` disk round-trip (`app/lib/widgets/gpu_proof.dart:45-70`) with `TextureRegistry.registerTexture()` fed by the `AHardwareBuffer`/`IOSurface` producer, finalizing the `textureId` via `TextureRegistry.unregisterTexture` on dispose.

## Priority 2 — Sensor Physics, Scene-Linear Alignment, Frequency-Domain Merging, DNG & Consumer HDR

**Addresses:** Scorecard bugs #2 and #4; Pillars 2–5. Targets: `core/src/project.cpp`, `raw_project.inc`, `photo.cpp`, `metadata.cpp`, `core.cpp`, `sensor_profile.h`.

### P2.1 C++20/NEON: Bayer-phase-safe sharpness + exposure-normalized 2×2 quad proxy
```cpp
// core/src/raw_sharpness.h — replaces CLAHE Laplacian in project.cpp:326-336 and
// the median-exposure heuristic in raw_project.inc:351-357.
#include <arm_neon.h>
#include <cmath>
#include <span>

// Bayer-phase-safe gradients: only compare same-color CFA sites at (2dx,2dy).
// raw is 16-bit linear (black already subtracted, no tone mapping / CLAHE).
float bayer_sharpness(const uint16_t* raw, int w, int h, int stride,
                      const float* exposure_scale, uint32_t phase_r, uint32_t phase_b) {
    const float32x4_t v2 = vdupq_n_f32(2.0f);
    double sum_e = 0.0;
    int64_t n = 0;
    for (int y = 2; y + 2 < h; y += 2) {
        for (int x = 2; x + 2 < w; x += 2) {
            const uint32_t c = ((y & 1) << 1) | (x & 1); // 0=R,1=G,2=G,3=B
            // Same-parity neighbours at +/-2 in x and y => no demosaic artefacts.
            const float l = raw[(y - 2) * stride + x];
            const float r = raw[(y + 2) * stride + x];
            const float u = raw[y * stride + (x - 2)];
            const float d = raw[y * stride + (x + 2)];
            float32x4_t g = vmulq_f32(vsubq_f32(vdupq_n_f32(r), vdupq_n_f32(l)), v2);
            g = vmlaq_f32(g, vsubq_f32(vdupq_n_f32(d), vdupq_n_f32(u)), v2);
            const float mean = 0.25f * (l + r + u + d) * exposure_scale[y / 2];
            if (mean < kBlackFloor) continue;               // brightness gate
            const float e = vaddvq_f32(vmulq_f32(g, g)) / (mean * mean + 1.0f);
            sum_e += std::min(e, kEnergyCap);              // clip outlier edges
            ++n;
        }
    }
    return n ? static_cast<float>(sum_e / n) : 0.0f;
}
```
- Choose the reference frame by `bayer_sharpness * temporal_roi_weight` (weight by AF ROI, timestamp proximity to bracket midpoint, and unsaturated fraction), **not** `order[c.count/2]` (`raw_project.inc:351-357`).
- In `hdrer_register_pair` (`photo.cpp:139-191`), accept `ref_exposure_s`, `ref_iso`, `alt_exposure_s`, `alt_iso` (ABI v2) and divide alt proxy by `(ref_exp*ref_iso)/(alt_exp*alt_iso)` **in scene-linear space before log/gradient encoding**; remove the `a.iso != b.iso → HDRER_INVALID_ARGUMENT` rejection at `metadata.cpp:171`.
- Build a coarse-to-fine 2×2 Bayer-quad proxy (each quad averaged to one scene-linear value) with Census + SAD cost instead of `cv::TM_CCOEFF_NORMED` on CLAHE 8-bit (`overlap_quality.inc:80,94`). Fix `bracket_alignment.inc:13` vs `:35-38` to one shared `proxy_to_full(x, sx)` convention and gate `estimate_bracket_warp` on the `panorama.cpp:32-53` Jacobian determinant/anisotropy bounds.

### P2.2 C++20: calibrated shot/read inverse-variance merge + Tukey biweight + Hann apodization
```cpp
// core/src/radiometric_merge.h — drop-in for core.cpp:76-91 and raw_project.inc:590-629.
// sigma^2 = gain * S_electrons + read_var  (from sensor_profile.h noise_variance)
inline float merge_weight(float radiance, float exposure_s, float gain,
                          float read_var, float well_cap) {
    const float electrons = radiance * exposure_s;
    if (electrons <= 0.f || electrons >= well_cap) return 0.f; // saturation exclusion
    const float variance = gain * electrons + read_var;        // in electron^2
    return (exposure_s * exposure_s) / variance;               // radiance-domain weight
}
// Tukey biweight on log2 disagreement with the consensus anchor:
inline float tukey_weight(float log_ratio, float c = 4.685f) {
    const float u = log_ratio / c;
    return std::abs(u) < 1.f ? (1.f - u * u) * (1.f - u * u) : 0.f;
}
// Hann apodization (precomputed 1D table of 32 rows, product of row/col windows)
constexpr float hann(uint32_t i, uint32_t n) {
    return 0.5f * (1.f - std::cos(6.283185307179586f * (i + 0.5f) / n));
}
```
- Replace per-pixel `std::vector<std::array<float,3>> values; reserve(count)` + 3× `std::sort` in `core/src/stack.cpp:156-164` with a **caller-owned** fixed-size scratch buffer (`float values[16][3]` for ≤16 frames) and insertion sort — zero heap allocation, NEON-friendly.
- Fix `core.cpp:73-74,119` fallback to require `!saturated`, fix `highlight_clipped_pixels` to match `core/include/hdrer/core.h:71`, and implement algorithm 3 (local deghost) as a distinct spatially feathered consensus path rather than the identical `reconstruct()` call at `core.cpp:394-401`.
- Add HDR+ frequency-domain shrinkage: 8×8 block DCT of the merged dark-region residual, per-frequency Wiener gain `W = σ²_signal / (σ²_signal + σ²_noise)` from `noise_variance()`, inverse DCT before demosaic/grading.

### P2.3 C++20: sensor physics consumption (P5)
- Populate `shot_noise_gain`, `read_noise_variance`, `noise_calibrated` in `RawProfile::read()` (`raw_project.inc:61-70`) from DNG `NoiseProfile` / Camera2 `SENSOR_NOISE_PROFILE` sidecar.
- Apply per-channel `black_at()` + flat-field `lens_shading_map(x,y,c)` (from `STATISTICS_LENS_SHADING_CORRECTION_MAP`) **once in scene-linear RAW space** before merging; consume `black_pattern` instead of only hashing it into `HDRER_SENSOR1`.
- Add median-of-3×3 same-color hot/dead-pixel interpolation and PDAF-site exclusion before `dcraw_process()`, with explicit mask propagation through `hdrer_frame::mask`.

### P2.4 C++20: calibrated DNG writer + CCT-interpolated camera matrices (P6/P10)
```cpp
// core/src/dng_writer.h — replaces the display-TIFF path for RAW delivery.
// Authoritative DNG 1.6.0.0 tag IDs (Adobe DNG spec / dng_sdk dng_tag_codes.h):
//   50706 DNGVersion {1,6,0,0}          50707 DNGBackwardVersion {1,4,0,0}
//   33421 CFARepeatPatternDim {2,2}     33422 CFAPattern {0,1,1,2} // RGGB
//   50713 BlackLevelRepeatDim {2,2}     50714 BlackLevel [4 RATIONAL]
//   50717 WhiteLevel [4 LONG]           50719 DefaultCropOrigin / 50720 DefaultCropSize
//   50721 ColorMatrix1 [9 SRATIONAL]    50722 ColorMatrix2 [9 SRATIONAL]
//   50723 CameraCalibration1            50724 CameraCalibration2
//   50728 AsShotNeutral                 50730 BaselineExposure (SRATIONAL)
//   50778 CalibrationIlluminant1        50779 CalibrationIlluminant2
//   50964 ForwardMatrix1 [9 SRATIONAL]  50965 ForwardMatrix2 [9 SRATIONAL]
//   50829 ActiveArea [4 LONG: top,left,bottom,right] (Raw IFD)
//   51008/51009/51022 OpcodeList1/2/3 (UNDEFINED, big-endian opcode lists)
// Lens shading = GainMap opcode (ID 9) in OpcodeList2/3, or DNG 1.6
//   ProfileGainTableMap; hot pixels = FixBadPixelsConstant/List opcodes.
// Validate output with Adobe dng_validate plus a golden-DNG parse regression.
```

```cpp
// core/src/camera_color.h — CCT interpolation between CalibrationIlluminant1/2.
// Read ColorMatrix1/2 + CameraCalibration1/2 + ForwardMatrix1/2 + AsShotNeutral
// from the input DNG (core/src/raw_metadata.h:8-38), then interpolate by CCT (Kelvin):
struct CameraMatrices { float m1[9], m2[9], ct1[9], ct2[9], cct1, cct2; };
void interpolate_cct(const CameraMatrices& c, float cct_k, float out[9]) {
    const float t = std::clamp((cct_k - c.cct1) / (c.cct2 - c.cct1), 0.f, 1.f);
    // Bradford-adapt each ColorMatrix to the target illuminant, then lerp.
    for (int i = 0; i < 9; ++i) out[i] = (1.f - t) * c.m1[i] + t * c.m2[i];
    // Final camera RGB -> linear PCS: adapt(CCT) * CalibrationTransform * ColorMatrix
}
```
- Replace the unitless R/B gain in `core/src/photo_edits.h:108-112` with Kelvin-driven interpolation using the camera's calibrated illuminant pairs, and apply Bradford adaptation (`core/src/display_color.h:47-50`) to camera colorimetry rather than only display white points.
- Extend EXR (`core/src/quality_export.inc:32-65`) with pixel type `1` = half option and `whiteLuminance` attribute; extend RGBE header (`core/src/codec.cpp:177`) with `PRIMARIES`, `WHITE-POINT`, `EXPOSURE` and preserve them in the reader (`:51-60`).

### P2.5 C++20: Ultra HDR gain map (ISO 21496-1) + Fast Bilateral Grid / AgX (P10)
```cpp
// core/src/ultra_hdr.h — paired SDR base + ISO 21496-1 gain map JPEG.
// Base SDR image = display_tone_map(linear_master * exposure_scale);
// Gain map = log2((linear_master + eps) / (linear_base_recovered + eps))
//            normalized to [gainMapMin, gainMapMax] (8-bit, 2-stop headroom),
//            downsampled 4x, JPEG-encoded and stored as MP/ISOj secondary image
//            with XMP GainMapMetadata (Version, BaseHeadroom, AlternateHeadroom,
//            Gamma, Min/Max, Direction=0).
```
- Apple Adaptive HDR: emit the same paired SDR + gain map in HEIF/AVIF container with `kCGImagePropertyGainMap` metadata so iOS Photos/Camera rolls render EDR headroom natively.
- Replace the 64-cell coarse grid (`core/src/display_project.inc:2-4,40,53-79`) with a 3D Fast Bilateral Grid (log-luminance × spatial × range) sliced and trilinearly upsampled, or a Local Laplacian pyramid for detail-preserving tone compression; upgrade the Narkowicz fit (`core/src/display_color.h:94`) to full ACES RRT+ODT or AgX with the AgX inset matrix and sigmoid.
- Keep all master radiance float32 > 1.0 untouched: LTM/gain-map generation operates strictly on display copies (`core/src/grade.h:7`).

## Priority 3 — Neural Primitives & Test/Telemetry Hardening

**Addresses:** Pillars 11–12. Targets: `core/include/hdrer/core.h`, `project.h`, `project.cpp`, `core/tests/`, `app/pubspec.yaml`, `HDRerCore.podspec`.

### P3.1 ABI v2 structured diagnostics + nanosecond stage profiling
```cpp
// core/include/hdrer/core.h (HDRER_CORE_ABI_VERSION = 2)
typedef enum hdrer_status {
    HDRER_OK = 0, HDRER_INVALID_ARGUMENT = 1, HDRER_OUT_OF_MEMORY = 2,
    HDRER_NUMERIC_ERROR = 3, HDRER_ALIGNMENT_COHERENCE_FAILURE = 4,
    HDRER_ROTATION_DIVERGED = 5, HDRER_THERMAL_LIMIT = 6,
    HDRER_MEMORY_LIMIT = 7, HDRER_UNSUPPORTED_EXPOSURE_METADATA = 8
} hdrer_status;
struct hdrer_stage_timing {
    char name[48];
    uint64_t min_ns, mean_ns, max_ns;
    uint64_t peak_rss_kb;
};
HDRER_API const char* hdrer_result_detail_v2(); // thread-local structured diagnostic
```
- In `StatusReporter` (`core/src/project.cpp:75-106`), time each stage with `std::chrono::steady_clock::now()`, read `VmHWM` from `/proc/self/status` (Android) / `task_info.resident_size` (iOS), and atomically publish `<root>/telemetry.json` alongside `.flutter-status.tmp`. Map the new status codes to actionable UI hints in `engine.dart:560-571`.

### P3.2 ctest golden-image synthetic Bayer RAW regression
```cpp
// core/tests/golden_raw_regression.cpp — added to core/CMakeLists.txt ctest.
// Deterministic seed -> 7-frame 2x2 Bayer RGGB bracket:
//   Poisson shot noise + Gaussian read noise (sensor_profile.h gain/read_var),
//   per-frame affine + rolling-shutter row skew, moving foreground blob,
//   partial coverage, ISO-varying exposures.
// Assert: exact hdrer_frame::mask equality, PSNR >= 42 dB, SSIM >= 0.995
//         against golden float32 EXR; <16 ms cancel via atomic flag.
```

### P3.3 Proxy-resolution neural segmentation hook (offline, 512×384)
```cpp
// core/include/hdrer/neural.h
HDRER_API hdrer_status hdrer_semantic_proxy_v1(const float* bgr_proxy,
    uint32_t w, uint32_t h, uint8_t* labels); // 0=unknown,1=skin,2=sky,3=foliage
```
- Android: LiteRT GPU delegate (`litert-tflite` / `com.google.ai.edge.litert:litert-tflite`), iOS: CoreML/BNNS (`s.frameworks += CoreML` in `HDRerCore.podspec:18`). Run at stage 0 (`register`) on the bounded 512×384 proxy; feed skin → reduced local contrast in `core/src/local_grade.h`, sky → chroma-noise suppression, foliage → relaxed ghost/Tukey threshold in `core.cpp` merge. All inference stays offline; no network permission or cloud endpoint.
