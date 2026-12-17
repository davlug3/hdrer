# Professional camera upgrade — implementation and validation

## Audit

The original Flutter platform view already used Camera2 and AVFoundation, not a generic plugin. It selected only a rear manual Bayer camera, exposed fixed ISO/shutter/focus and regular EV brackets, and saved DNG files in app-owned capture sets. There was no video session, analysis stream, or sensor guidance. Preserve that working architecture and the existing offline OpenCV 5.1 / LibRaw pipeline.

## First implementation increment

| Feature | Android | iOS |
| --- | --- | --- |
| Rear lens choice | Enumerates exposed camera IDs with manual sensor and requested output | Enumerates wide/ultrawide/tele candidates; selected session validates requested format |
| Still format | JPEG or Bayer DNG, separate sessions | JPEG or Bayer DNG, separate sessions |
| Capture quality | Largest advertised output for the selected format; JPEG quality 1–100 | Photo preset with largest supported dimensions on iOS 16+; platform JPEG quality |
| Manual exposure | Camera2 AE off, sensor ISO and exposure duration | AVFoundation custom exposure and manual bracket settings |
| Automatic exposure / compensation | Single shot, only if supported; native compensation indices/step | Single shot, only if supported; native bias range (0.1 EV UI steps) |
| Focus | Continuous AF if available, manual lens diopters via normalized control, freeze at sequence start | Continuous AF, native custom lens position and lock for sequence |
| White balance | Advertised AWB presets and lock; sequences lock auto WB or require fixed preset | Native auto WB lock; temperature and tint where custom gains supported, reject out-of-range gains |
| Aperture | Advertised variable-aperture values only | Fixed lens aperture reported; no simulated aperture |
| Torch | Available camera flash unit, continuous torch request | Available torch mode |
| Capture | Single, regular shutter bracket, custom ordered EV offsets, ISO bracket, sequential burst | Same, via native photo/bracket requests |
| Preview | Native preview with optional thirds grid (not embedded in media) | Same |
| Settings | Per-camera and format local preferences, reset; torch never restored automatically | Same |
| Integration | Original DNG/JPEG saved before import; formats cannot mix within processing project | Same |

Sequences stay capped at seven frames (or a lower native capacity) and at the remaining project capacity. Uneven EV offsets are retained in requested order. Invalid or duplicate offsets and ISO values are rejected. White balance settings may affect metadata rather than Bayer sample values. ISO brackets and bursts are capture modes, not guarantees that any particular merge algorithm will accept that set. The existing per-angle processing choices remain authoritative. Sequential burst is not a claimed high-speed burst. Preview exposure can be capped to maintain responsiveness on Android; still exposures use the requested duration.

Android uses the requested JPEG output surface and native JPEG encoding; iOS uses AVFoundation photo settings. No RAW conversion pretending to be JPEG capture. Maximum output is subject to native session validation; do not silently select another format/lens. Native still output also writes a JSON sidecar with available measured capture metadata (Android sensor timestamp and exposure/ISO, iOS EXIF fields), exported alongside the original. The original embedded metadata remains authoritative and missing sidecar fields are not guessed. Capture originals remain in app-owned folders; interrupted sets are exportable but not imported as complete angles. The app retains its existing JPEG/RAW project separation and maximum count. A single still may be imported for direct stitching; it is not a multi-frame merge.

## Remaining implementation increments (not exposed as working controls)

1. Capture session negotiation: more resolution/aspect choices, front and external cameras, physical sub-camera IDs inside logical devices, HEIF, RAW+processed pairs, ProRAW, flash, metering regions, priority AE, AE lock, single/tap/tracking AF, zoom, and Android calibrated manual Kelvin/tint. Validate combinations rather than just enumerating formats.
2. Scheduling and sensor integration: focus and WB brackets, interval/time-lapse, dedicated long-exposure mode, panorama gyro/level/overlap tracking, missing-angle assistance, retakes, richer per-frame metadata and computational capture presets. Existing angle grouping and processing remain available.
3. Professional recording: separate video capture session and capability contract; enumerate encoder/profile/resolution/frame rate combinations, validate capture and codec together. Implement MediaCodec or CameraX recording as appropriate on Android and AVFoundation/VideoToolbox on iOS, with explicit audio permissions, source and routing, HDR/Log color metadata, rate control and orientation. No RAW video or ProRes promise on unsupported devices. Verify files using media inspection.
4. GPU/analysis preview: scopes, zebra, false color, peaking, clipping, magnification, preview LUT and desqueeze, level, safe area, storage/battery/thermal and audio metrics. Analysis must be isolated from originals. Full-screen one-handed viewfinder and review/preset management need further UX work.
5. Physical verification: inspect actual EXIF/DNG exposure, ISO, WB, aperture and orientation for each supported lens/format; verify lock stability, uneven brackets and moving scenes. Measure latency, peak memory, camera lifecycle/recovery, storage exhaustion and thermal behavior on Android and iOS. CI compilation and pure Dart tests are not device evidence.

## Tests

`app/test/capture_plan_test.dart` checks regular brackets, equal exposure stacks, custom uneven and unordered exposure lists and independent ISO sequences, and rejects out-of-range/duplicate values. The mobile workflow analyzes/tests Flutter and builds native Android/iOS binaries. Neither this document nor an unverified build claims hardware support beyond actual selected-session validation.
