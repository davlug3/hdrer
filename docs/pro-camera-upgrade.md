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
3. Professional recording: the separate SDR session described below now exists. Remaining: in-recording manual exposure adjustment, bitrate overrides, rate-control modes, HDR/Log and higher-bit-depth color metadata, external audio routing, gain/monitoring, slow-motion conforming, AV1 and RAW video. No unsupported codec promise.
4. GPU/analysis preview: scopes, zebra, false color, peaking, clipping, magnification, preview LUT and desqueeze, level, safe area, storage/battery/thermal and audio metrics. Analysis must be isolated from originals. Full-screen one-handed viewfinder and review/preset management need further UX work.
5. Physical verification: inspect actual EXIF/DNG exposure, ISO, WB, aperture and orientation for each supported lens/format; verify lock stability, uneven brackets and moving scenes. Measure latency, peak memory, camera lifecycle/recovery, storage exhaustion and thermal behavior on Android and iOS. CI compilation and pure Dart tests are not device evidence.

## Tests

`app/test/capture_plan_test.dart` checks regular brackets, equal exposure stacks, custom uneven and unordered exposure lists and independent ISO sequences, and rejects out-of-range/duplicate values. The mobile workflow analyzes/tests Flutter and builds native Android/iOS binaries. Neither this document nor an unverified build claims hardware support beyond actual selected-session validation.

## Professional video increment

Studio Import → Videos → Record video opens an independent native platform view. The still camera and its RAW/JPEG capture session are unchanged. Choose a complete advertised recording combination rather than assembling independently valid settings.

- Android: Camera2 session + MediaRecorder MP4 output. Legacy normal CamcorderProfile dimensions, target frame rate, bitrate and audio settings constrain the candidate list. Only rear camera IDs with a numeric profile, matching MediaRecorder stream size, matching fixed AE FPS range, and a MediaCodecList encoder accepting the dimensions/rate/bitrate are eligible. H.264 and HEVC are offered separately if the encoder advertises the complete configuration. Native session configuration and recorder preparation can still reject combinations. The system recorder selects the encoder, so hardware acceleration, actual bitrate and bit depth are not guaranteed by enumeration.
- iOS: AVFoundation MovieFileOutput MOV capture. Rear physical wide/ultrawide/tele candidates expose 8-bit SDR-compatible source formats with sRGB and discrete frame rates, then the selected active session reports its available movie codecs. H.264, HEVC and supported ProRes 422 variants may be offered. Native format and codec are rechecked after audio input changes. Actual encoder bit depth and color metadata are not asserted solely from capture format.
- Audio is explicitly off by default; enabling microphone audio requests the runtime permission. If denied, recording does not start with silent substitution. Stabilization is optional where reported; requested state is recorded, not assumed to prove physical stabilization.
- The live preview is native and monitoring provides Android microphone peak magnitude or iOS average dBFS (not calibrated SPL), free storage, and elapsed time. No monitoring overlays are embedded.
- On stop, inspect container tracks before renaming the partial file. Android checks codec, size, audio presence and positive duration using MediaExtractor. iOS checks codec fourcc, coded dimensions, audio and duration using AVURLAsset. Record requested frame rate and reported frame-rate metadata when available, not a claim of constant frame timing. A JSON sidecar records evidence; bitrate is target/estimated, not exact. Failed or interrupted originals remain in their app-owned capture directories and are marked unverified if metadata is absent.
- Saved videos is independent of still angle projects. Native review supports playback, pause and seeking; clip titles are stored separately rather than replacing media. Export preserves the original file and accompanying metadata. Delete requires explicit confirmation. No transcoding, network transfer or video-to-HDR import.
- Start, stop, native error and app pause paths close or finalize the recording; hardware interruption, thermal behavior, orientation and codec-specific quality require device validation. Manual video ISO and shutter duration are now exposed only when the selected camera reports real ranges and shutter is constrained to the selected frame budget. Preview exposure can be applied before recording; shutter angle is derived from duration and target frame rate. Settings are not adjustable while recording. This is not yet a fully manual video camera. In particular, no CBR/VBR, Log/PQ/HLG, external microphone selector, force-10-bit or RAW-video control is exposed.
- Automated pure Flutter tests verify profile validation, opened-profile consistency, and completion-path/sidecar requirements. Android/iOS builds and physical output verification remain required.
