# Pro Camera — Full-Feature Implementation Specification

Status: implementation plan. This document describes target behavior; it does not claim that unimplemented features or device support already exist.

Repository baseline: `main` at `01359e670c8239573934590f2a79a32f560249e9`.
Existing implementation: `app/lib/pro_camera.dart`, `app/lib/capture_plan.dart`, `app/platform/android/ProCamera.kt`, `app/platform/ios/ProCamera.swift`, `app/lib/saved_captures.dart`, and `docs/pro-camera-upgrade.md`.

## Product goal

Make Pro Camera a complete still-photo and video camera inside HDRer while preserving the existing Camera2 / AVFoundation native capture architecture and the offline HDRer processing pipeline.

The camera must:
- Expose a coherent professional workflow rather than a long settings form.
- Report actual per-device and per-session capabilities; never show a control as supported merely because an API constant exists.
- Preserve original capture files and metadata.
- Keep photo, video, computational capture, and processing projects distinct but interoperable.
- Degrade gracefully when hardware or OS versions do not support a feature.
- Never silently substitute a different lens, format, frame rate, exposure, codec, or color profile.

## Existing baseline

Already present in the current codebase (subject to device verification):
- Native Android Camera2 and iOS AVFoundation still capture.
- Bayer DNG and JPEG still capture in separate capture sessions.
- Manual ISO and shutter, manual focus where available, AWB controls, conditional Kelvin/tint, zoom, torch, and capability-reported aperture.
- Exposure bracketing, custom EV sequences, ISO bracketing, and sequential burst.
- Camera selection, grid overlay, capture sidecars, and saved capture sets.
- A separate basic SDR video recorder, saved-video review, and limited manual video exposure controls.
- Existing Flutter capture-plan tests and Android/iOS CI builds.

Do not rewrite these systems without a demonstrated limitation. Extend them behind explicit capability models and tested session configurations.

## Capability and session architecture

### Capability model

Introduce a versioned native-to-Dart capability schema. Each capability should include:
- `supported`, `reason` when unavailable, and any native range/step/enum values.
- Camera identity, logical/physical lens identity, facing, focal length, equivalent focal length where known, aperture, sensor size/pixel array where available.
- Supported output formats, dimensions, aspect ratios, frame rates, stabilization modes, flash/torch, AF/AE/AWB modes, metering regions, focus/exposure ranges, and concurrent stream combinations.
- Session validation results for the exact requested combination.

Do not infer support from model names or generic OS versions. Query native hardware and validate the complete requested session. Cache only stable discovery data; revalidate active session options at open/configure time.

### Android

Use Camera2 for pro capture. Query CameraCharacteristics, available request/result keys, capabilities, stream map, physical camera IDs, high-speed video capabilities, and advertised stream-use-case support. Use CameraDevice session configuration as the final authority. Respect guaranteed stream combinations; do not assume preview + RAW + YUV analysis + encoder can coexist.

Use CameraCaptureSession / CaptureRequest for per-frame AF, AE, AWB, metering, exposure, focus, zoom/crop, flash and stabilization controls. Use ImageReader for RAW/YUV/JPEG outputs as appropriate. Use MediaCodec/MediaRecorder only after validating encoder support and the complete recording configuration. Keep manufacturer Camera2 Extensions optional and separately identified; do not silently replace manual capture with an OEM extension.

### iOS

Use AVFoundation device discovery, AVCaptureDevice formats, activeFormat, AVCapturePhotoOutput and AVCaptureMovieFileOutput or a separately validated AVAssetWriter pipeline. Query photo codecs, RAW pixel formats, max photo dimensions, bracket support, available frame-rate ranges, stabilization, color spaces, HDR support, and device controls. Validate session topology and device configuration after each input/output change.

Apple ProRAW must be exposed only where the OS and device explicitly offer the corresponding format/API. Do not label generic Bayer DNG as ProRAW. Likewise, do not claim Log, 10-bit, HLG, or Dolby Vision from a codec name alone; inspect and preserve actual format/color metadata.

### Cross-platform contract

Dart requests typed intent; native code returns applied settings and measured result metadata. Every capture/recording operation records requested, applied, and measured values separately. UI shows unavailable/unsupported reasons and actual applied settings. All native asynchronous callbacks must be generation-scoped and safe through app lifecycle, camera interruption, permission changes, and disposal.

## Product modes and feature requirements

### A. Photo mode

1. Capture formats:
   - JPEG with quality control where native API exposes it.
   - HEIF/HEIC where supported.
   - Bayer RAW DNG where supported.
   - RAW + processed pair in one user action when a valid concurrent/paired capture path exists.
   - Apple ProRAW only on explicitly supported Apple devices and APIs.
   - Preserve embedded metadata, orientation, color profile, and original bytes.
2. Exposure:
   - Auto exposure, exposure compensation, AE lock, manual ISO/shutter.
   - Exposure time and ISO ranges/steps from the active camera.
   - Exposure meter and clipping warnings.
3. Focus:
   - Single AF, continuous AF, manual focus, AF lock, and tracking where supported.
   - Tap-to-focus region, focus reticle, focus distance/position readout.
   - Separate focus and exposure regions when supported.
4. Metering:
   - Matrix/evaluative, center-weighted, and spot modes only where native API supports them.
   - Tap-to-meter and AE lock; show the actual selected mode.
5. Color:
   - AWB presets, AWB lock, manual Kelvin/tint or gains where native support exists.
   - Color-space selection only for advertised output/session combinations.
6. Lens and optics:
   - Front/rear camera selection; enumerate logical and physical lenses.
   - Clearly label ultrawide/wide/tele/macro based on discovered focal lengths and device metadata.
   - Optical lens switching only through valid native device selection; distinguish optical from digital zoom.
   - Variable aperture only when the device reports controllable aperture values.
   - Flash modes (off/auto/on/redeye/torch) only when supported.
   - OIS/EIS selection and reporting only when available.
7. UX:
   - Full-screen viewfinder, shutter, lens selector, zoom, exposure compensation, quick ISO/shutter/focus/WB controls.
   - Expandable advanced panel, one-handed layout, landscape/tablet adaptation, configurable controls.
   - Photo presets are editable starting points, not hidden overrides; show every applied value.

### B. Live monitoring and viewfinder tools

Build a dedicated analysis pipeline that never modifies original capture buffers:
- Luma histogram and RGB histogram.
- Waveform monitor.
- Zebra highlight/shadow thresholds.
- False color with documented luminance mapping.
- Focus peaking with adjustable sensitivity.
- Focus magnification / punch-in.
- Highlight and shadow clipping alerts.
- Electronic level, horizon, thirds/golden-ratio/crosshair grids.
- Aspect-ratio guides and safe areas.
- Anamorphic desqueeze preview.
- Preview LUT/look preview with explicit preview-only vs baked-output distinction.

Implementation:
- Android: YUV analysis stream via ImageReader or a validated GPU path; close every Image promptly and apply backpressure/frame skipping.
- iOS: AVCaptureVideoDataOutput or supported preview sample-buffer path; avoid retaining sample buffers.
- Flutter receives compact overlay/telemetry state, not full-resolution frames through a method channel.
- GPU processing should be isolated and measured; scopes must not reduce capture reliability. If analysis stream conflicts with a RAW/video session, disable it with a clear reason.

### C. Computational capture

1. HDR exposure sequences: configurable frame count and EV spacing, custom uneven offsets, sequence validation, stable focus/WB, per-frame metadata, retake individual frame, motion warning.
2. Focus bracketing: supported lens positions, frame plan, overlap guidance, progress, retakes, and handoff to a focus-stack processing workflow.
3. White-balance bracketing: only if native capture can apply distinct WB settings per frame; do not simulate by post-processing RAW.
4. Intervalometer/time-lapse: interval, duration, frame count, start delay, screen-off policy, battery/storage estimate, pause/resume and recovery.
5. Long exposure: sensor-native exposure where possible; otherwise clearly identified multi-frame computational accumulation. Do not promise bulb mode if the platform cannot hold a sensor exposure.
6. Panorama: gyro/level guidance, overlap indicator, yaw/pitch progress, missing-angle warning, retake, and stitch handoff. Do not claim alignment accuracy without device testing.
7. Motion-aware capture: detect motion from preview/gyro where possible; warn when a bracket or stack is likely to ghost.
8. Presets: landscape, architecture/interior, low light, macro/focus stack, HDR bracket, and panorama. Each preset must be capability-aware and editable.

### D. Video mode

1. Recording profiles:
   - Enumerate complete valid combinations of camera, resolution, aspect ratio, FPS, codec, bit depth, dynamic range, stabilization, and audio.
   - H.264/AVC and HEVC/H.265; AV1 only when encoder and container support are verified.
   - 24/25/30/50/60/100/120/240 FPS only when the selected camera + encoder support the exact combination.
   - Target bitrate and rate-control mode (CBR/VBR/quality) only when the selected encoder exposes and accepts them.
2. Manual controls:
   - ISO, shutter duration and shutter angle; enforce shutter/frame-duration constraints.
   - Manual focus and WB while recording only when native session permits.
   - Exposure compensation and AE/AF lock.
   - Show when a setting is locked by the active recording session.
3. Image pipeline:
   - HDR HLG/PQ and Log only when source format, encoder, container and metadata all support the requested mode.
   - 10-bit only when end-to-end bit depth is verified.
   - Color-space / transfer / primaries metadata preservation.
   - LUT preview; never bake LUT unless explicitly requested and supported.
   - Anamorphic desqueeze preview and metadata.
4. Audio:
   - Explicit permission and audio-off default.
   - Select available built-in/external input routes.
   - Input level meter, peak warning, gain only where controllable, monitoring route only where supported.
   - Record channel count, sample rate, route and interruptions in sidecar.
5. Monitoring and reliability:
   - Stabilization mode, dropped-frame telemetry where measurable, audio peaks, storage/battery/thermal status, elapsed time and remaining-time estimate.
   - Start/stop/interruption finalization and recoverable partial files.
   - Validate resulting container tracks, codec, dimensions, duration, frame-rate evidence, audio, color metadata and actual file size before marking verified.
6. Slow motion:
   - Capture high frame rate only when supported; conform playback frame rate in a separate export step.
   - Preserve original high-frame-rate source and record conform settings.

### E. Review, library and export

- Unified capture library with distinct photo, sequence, time-lapse, panorama and video collections.
- Session/project grouping, tags, favorites, search and filters.
- RAW/processed-pair association and sequence manifest.
- Thumbnail generation without modifying originals.
- Metadata inspector and requested/applied/measured settings.
- Batch selection, export/share, original-preserving copy, and sidecar inclusion.
- Storage usage, safe cleanup, interrupted-capture recovery and integrity checks.
- Explicit confirmation for destructive deletion.
- Export formats and conversions only when implemented and verified; no fake format conversion.

### F. Reliability and diagnostics

- Permission denied/revoked and camera unavailable states.
- Camera interruption, app background/foreground, phone call, audio route changes and device rotation.
- Thermal and low-battery warnings; never override OS thermal policy.
- Storage preflight and mid-capture exhaustion handling.
- Bounded queues and memory budgets for RAW bursts and analysis frames.
- Atomic writes/manifests; never mark an incomplete sequence complete.
- Native diagnostics with redaction; no image content or sensitive metadata in logs by default.
- Capability report export for debugging.
- Per-device feature matrix built from actual test evidence.

## Flutter UI architecture

Keep platform-specific behavior in native Kotlin/Swift and presentation/orchestration in Flutter.

Suggested Dart modules:
- `camera_capabilities.dart`: versioned capability model.
- `camera_session.dart`: session request, negotiation and applied configuration.
- `photo_capture_plan.dart`: still/RAW/bracket/focus/interval plans.
- `video_recording_plan.dart`: complete video profile validation.
- `camera_telemetry.dart`: scopes, audio, storage, battery and thermal state.
- `capture_manifest.dart`: schema-versioned capture records.
- `capture_library.dart`: browse/review/export/recovery.
- UI widgets grouped by viewfinder, controls, scopes, recording HUD and review.

Use typed platform messages and explicit error codes. Avoid one giant method-channel map with undocumented keys. Keep existing native view/channel compatible during migration, then version the bridge.

## Testing strategy

### Dart unit tests
- Capability parsing, unknown schema versions, unsupported reasons and range validation.
- Session/profile combination validation.
- Exposure, ISO, focus and WB bracket plans.
- Interval/time-lapse scheduling, duration and storage estimates.
- Video FPS/shutter/codec/bit-depth/color-profile constraints.
- Manifest serialization, interrupted sequences and recovery.
- UI state transitions and settings persistence.

### Android instrumentation / device tests
- Camera enumeration and logical/physical lens mapping.
- Manual sensor/AF/AE/AWB/regions, RAW/JPEG/HEIF and RAW+processed pair.
- Preview + analysis + capture combinations.
- Still burst, focus/EV sequence, flash, stabilization.
- Video profile matrix, audio routing, slow motion and output metadata.
- Lifecycle/interruption, storage exhaustion, thermal and repeated open/close.
- Verify DNG/EXIF values against requested/applied/result metadata.

### iOS device tests
- Camera discovery, formats, lens switching, focus/exposure/WB regions and locks.
- JPEG/HEIF/RAW/ProRAW where offered; photo dimensions and bracket capture.
- Analysis stream with each supported capture session.
- Video codec/FPS/HDR/Log/10-bit/audio combinations.
- Lifecycle/interruption, route changes, storage exhaustion, thermal and repeated session changes.
- Verify EXIF, RAW metadata, color metadata and container tracks.

### CI policy
- SDK-dependent checks run in GitHub Actions, not on the paired Termux device.
- CI must run Dart tests, Android build/tests, iOS build/tests, and native unit tests where runners permit.
- macOS runner capacity delays must not be worked around by deleting required checks.
- Physical camera behavior cannot be certified by CI compilation. Maintain a manual device test matrix with device/OS/build, supported features, sample evidence and pass/fail.

## Delivery phases and exit criteria

### Phase 0 — Architecture and capability foundation
- Typed capability schema, native discovery, exact session negotiation, diagnostics.
- Exit: no false-positive controls; unsupported features explain why; tests cover schema and negotiation.

### Phase 1 — Complete still-photo camera
- AF/AE/metering regions, locks, lens mapping, flash, RAW+processed pairs, HEIF, format metadata.
- Exit: verified photo outputs and metadata on representative Android and iOS devices.

### Phase 2 — Monitoring tools
- Histogram, waveform, zebra, false color, peaking, magnification, level and guides.
- Exit: analysis overlays verified against known test charts and do not destabilize capture sessions.

### Phase 3 — Computational capture
- Focus/WB brackets, intervalometer, time-lapse, long exposure, panorama guidance, motion warnings.
- Exit: deterministic plans, recoverable sessions, output handoff and real-scene validation.

### Phase 4 — Professional video
- Profile negotiation, full manual controls, audio routing, color modes, stabilization and slow motion.
- Exit: verified media containers and metadata for every advertised profile.

### Phase 5 — Library and workflow polish
- Review, manifests, batch export, presets, recovery and configurable controls.
- Exit: no original loss; all captures are discoverable and exportable with metadata.

### Phase 6 — Hardware qualification and release
- Device matrix, performance, thermal, storage, lifecycle and image-quality testing.
- Exit: documented tested devices and limitations; all required CI green; no unsupported claims.

## Non-goals and guardrails

- Do not promise identical Android/iOS feature parity.
- Do not promise manual aperture on fixed-aperture phones.
- Do not equate DNG with Apple ProRAW.
- Do not equate HEVC with HDR, 10-bit, or Log.
- Do not claim a frame rate, bitrate, stabilization mode, color profile or external audio route until the active configuration and output validate it.
- Do not add a new camera abstraction that removes Camera2/AVFoundation control.
- Do not route full-resolution video frames through Flutter method channels.
- Do not alter the HDRer processing pipeline merely to add capture controls; integrate through stable original files and manifests.

## References

- Android Camera2 characteristics and capabilities: https://developer.android.com/reference/android/hardware/camera2/CameraCharacteristics
- Android Camera2 RAW capability: https://developer.android.com/reference/android/hardware/camera2/CameraMetadata#REQUEST_AVAILABLE_CAPABILITIES_RAW
- Android Camera2 capture sessions and stream use cases: https://developer.android.com/media/camera/camera2/capture-sessions-requests
- Android Camera2 Extensions: https://developer.android.com/media/camera/camera2/extensions-api
- Apple AVCapturePhotoOutput: https://developer.apple.com/documentation/avfoundation/avcapturephotooutput
- Apple still and Live Photo capture: https://developer.apple.com/documentation/avfoundation/capturing-still-and-live-photos
