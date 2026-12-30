# HDRer — Progress

Current implementation status relative to `SPECIFICATION.md`. Maintained per SPEC §29. [D] features remain unverified in this file until validated on physical hardware (record results in `TESTING.md`).

Source of truth for what exists: `FEATURE_INVENTORY.md` (full per-section audit). Phased plan: `ROADMAP.md`.

---

## Implemented (substantial)

- **C++ engine core:** versioned C ABI (error codes, caller-owned buffers, no C++/exceptions/STL across boundary), HDR merge rows with response LUT and motion halo, 16-bit sRGB tone encoding (display-only), RGBE/Radiance codec, Debevec response calibration, SIFT/ORB registration (AKAZE unavailable in OpenCV 5.1 SDK) with similarity/affine/homography selection, ECC direct alignment, dense optical flow registration, automatic algorithm selection, phase-translation fallback, stack modes (average/majority/clean plate/add/lighten/darken/median/well-exposed/screen/Mertens/sigma-clip/robust trimmed-mean), LibRaw linear 16-bit RAW decode (fixed settings), 5-stage native project workflow (register/calibrate/merge/master/preview) mapped to 13 spec stages with progress, cancellation, reset, export (float EXR / 16-bit TIFF).
- **Flutter app (experimental):** 5-window workspace (Projects, Import, Merge, Stitch, Export), Organize modal, PhotoEditView (34-field edit model, presets, undo/redo, history), PhotoViewScreen, ResultViewer, Pro Camera (Camera2 Android / AVFoundation iOS), Saved Captures, Saved Videos, experimental RAW import (DNG/NEF/ARW/CR2/CR3/RAF), per-angle merge settings, project persistence/reopen, 13-stage pipeline with dependency tracking (StageTracker + StagePipeline), cancellation, confirmed stage resets, checksums on imported copies, export (EXR/TIFF/PNG/HDR/stack).
- **FFI bindings:** ffigen-generated from C headers (2210 lines, 49 functions), ABI version negotiation at startup with mismatch diagnostic.
- **Scorecard modernization (M0–M5, `375c73a`):** sensor profile v2 + native ingestion; inverse-variance merge with Tukey rejection/feathering; scene-linear sharpness reference selection (no CLAHE scoring); exposure-normalized registration incl. mixed ISO; gyro sidecar parse/integrate/rolling-shutter unwarp/prior with divergent reporting; native DNG writer; EXR half + `whiteLuminance`; RGBE metadata with deterministic exposure scaling; fast-bilateral-grid local adaptation; AgX-style and ACES RRT/ODT operators; Ultra HDR gain-map + MPF assembly (export format 3); CCT camera-color recording (LibRaw still develops); semantic-aware chroma NR; NEON luma + bounded stack-strip workers; mesh zero-field/global parity + overlap coherence-gate fixes (photo_parity now passes in full); atomic cancel token + per-stage `telemetry.json`; ABI v2/C++20. 20/20 native tests pass on Termux ARM64 (see `TESTING.md`).
- **Tests:** Dart unit/widget tests in `app/test/`; C++ smoke + parity tests in `core/tests/`.
- **Docs:** `SPECIFICATION.md`, `README.md`, `AGENTS.md`, `DESIGN.md`, `UX.md`, `UI.md`, `docs/*`, `FEATURE_INVENTORY.md`, `ROADMAP.md`, `ARCHITECTURE.md`, `DECISIONS.md`, `TESTING.md`, `PROGRESS.md`.

## Partial

- Alignment: multiscale alignment pending (ORB/SIFT/ECC/optical flow/auto selection/mesh-based local warping implemented; AKAZE explicitly unavailable with the pinned SDK).
- Merge methods: MFNR, focus stacking, long exposure, super-resolution pending (Mertens/sigma-clip/robust trimmed-mean implemented).
- HDR: extended merge rows with extended statistics (highlight/shadow clipping, dynamic range stops, saturation fraction), local deghost algorithm stub (conservative - keeps reference anchor for motion pixels), dynamic range estimation. Full local deghosting, dynamic-range estimation refinement, saturation-aware merging pending.
- Panorama: equirectangular projection, full bundle adjustment, automatic focal calibration, full 360 pole-to-pole, HDR/mixed-exposure panoramas, manual correction missing.
- Editor: shared 34-field serialization, native linear color development, bounded local-detail and noise reduction, manual lens distortion/vignette, crop coverage mask and rotate, presets, copy/paste, undo/redo, persistent adjustment history. Preview remains an approximation. Color wheels, perspective, local/gradient/brush masks, Lensfun profiles, automatic upright and named snapshot comparisons pending.
- Workflow: five durable native checkpoints controllable from Merge/Stitch, resume and confirmed rerun, cache reuse with geometry-key invalidation. The 13 spec labels are not 13 independent native operations; grouped operations remain atomic.
- **Phase 4:** eight tone operators (incl. AgX-style and ACES RRT/ODT), six output spaces, ICC matrix/TRC import/embedding, .cube LUTs, linear EXR and 16-bit TIFF with HLG/PQ signals; professional SDR proof viewer. Hardware HDR/wide-gamut display, input-profile handling, CLUT ICC and device validation remain pending.
- Viewer: native proof and inspection controls implemented; hardware HDR/wide-gamut, full EXIF tags and tiled display remain outstanding.
- Camera/video: partial. Android focus bracketing (JPEG or Bayer DNG): capability-gated manual lens positions (0 near, 1 far), fixed ISO/shutter and WB across the set, validates reported stationary lens state and target within half a percent of lens travel before each still, checks still metadata again, and preserves originals/sidecars even on incomplete capture. Focus-bracket folders are export-only until a real focus-stacking stage exists; they are not imported automatically or selectable as HDR angles. iOS focus bracketing not implemented. Both platforms expose native JPEG digital zoom using advertised range, reset to 1× each session; RAW is uncropped. Android optional hardware OIS uses advertised native modes, with requested and actual mode in sidecars; iOS reports `isLensStabilizationDuringBracketedCaptureSupported` and enables lens stabilization on manual brackets when requested (device validation pending). Both platforms record gyro windows (sidecar schema v2) consumed by the core prior/unwarp; neither claims true zero-shutter-lag capture (`zeroShutterLag: false`). Device-level crop, lens quantization, settling and OIS verification pending. Metering, broader locks, optical zoom beyond explicit lens selection, iOS manual OIS, CBR/VBR, HLG/PQ/Log and full audio controls remain pending.
- Monitoring: partial. Android photo/video standby: optional bounded 128-pixel SDR preview RGB readback (up to 2 Hz), RGB/luma histogram, luma waveform, RGB parade, vectorscope, false-color/zebra/edge maps, preview clipping and battery/storage/thermal telemetry. No extra camera output; polling pauses during capture/recording or when collapsed, pixel sampling suspends at severe Android thermal status. iOS reports battery/storage/thermal only, with explicit scope-unavailable reason. Scope values are approximate display-referred 8-bit codes, not RAW/HDR or calibrated sensor measurements. Maps are separate from viewfinder and never embedded. Device validation and further professional controls remain pending.
- File manager, media library, metadata (XMP/IPTC/sidebars): missing.
- Projects: managed files only; referenced files, duplication/archiving/relocation/relinking missing.
- Import/export: share sheets, project archives, batch export, custom naming, separate export presets missing.
- Backup/performance/task queue: partial (auto-save, checkpoint resume, task wrapper only).

## Missing (not started)

- §6 Remaining monitoring overlays (partial implementation)
- §18 File management
- §19 Media library
- §30 Calibration and astro stacking
- §31 Capture automation
- §34 Output and delivery additions (gain-map HDR, linear DNG, multi-layer EXR, GPano, C2PA)
- §35 Pipeline and infrastructure (recipes, headless CLI, plugin API, offload, WebDAV/SMB)

## Required documentation

Created: `FEATURE_INVENTORY.md`, `ROADMAP.md`, `ARCHITECTURE.md`, `DECISIONS.md`, `TESTING.md`, `PROGRESS.md` (this file).

Pre-existing: `SPECIFICATION.md`, `README.md`, `AGENTS.md`, `DESIGN.md`, `UX.md`, `UI.md`, `docs/roadmap.md` (Python/Termux P0–P8 lineage).

## [D] features pending device validation

All hardware-dependent features (§2 camera, §5 video, §6 monitoring, §7 capability registry, §27 platform, §28 device tests, §31 capture automation, §34 device-verified exports) are unverified until tested on physical Android/iOS devices and recorded in `TESTING.md`.

## Known defects / limitations

- No per-ABI binary size budget or regression check.
- OpenCV 5.1 pinned; do not downgrade to OpenCV 4 to work around failures (AGENTS.md).
- iOS unsigned IPA requires user-managed signing/SideStore; no permanent free provisioning promise.
- Desktop CI compilation does not establish device performance or visual quality.
- Android ARM64 full native build linked against the pinned OpenCV 5.1.0 SDK and bundled LibRaw. Host photo-module build/parity and device execution remain unverified; the local WSL OpenCV source build picked Windows MinGW codec headers.


### Global resource monitor and controls

App-wide UI: shared non-blocking activity leases (including native render checkpoints, preview development, grouping, imports/exports and capture/recording preparation/finalization), fixed resource status strip with 2-second foreground sampling, and double-tap/accessible reset for adjustment and playback sliders. CPU measures this process across all logical cores; RAM is process RSS/peak plus device total and Android available RAM when reported. Storage is the app's actual volume's free/total capacity. No system-wide CPU or iOS free-RAM estimate is fabricated; unavailable readings show a dash. Polling stops in background, avoids concurrent samples, and uses no camera stream or image buffers. Reset defaults follow neutral editor/merge settings and sensor-clamped camera/video defaults; crop width/height reset to largest valid remaining extent. No change to OpenCV or LibRaw.

## 2026-12-18 — Current development checkpoint

Implementation baseline: `08e4ed5a61dc6a208c86626fe58f1aea0c4d46a4` on main. Work continues directly through GitHub when Local Commander is offline; do not block on device availability for host-testable changes. Do not report device validation without actual hardware evidence.

- Unified non-destructive Develop controls: source edits, angle radiance gains, saved display recipe and temporary viewer offsets remain separate. Originals and float masters preserved.
- Bounded inspection proxies, cached diagnostics, overlap-aware multiband skipping and Flutter live exposure shader implemented (d187e2f, 46ee9dc). Dart syntax fix 9cb1efd.
- Android and iOS CI split (805126a); successful main builds publish independent prereleases (99056cc), retaining Actions artifacts. Android signed ARM64 APK and checksum when signing is configured, otherwise debug APK; iOS unsigned IPA requires personal signing. Release asset presence has not been independently checked.
- Native Vulkan/Metal compute was initially deferred. Existing GPU inspection shader retained; CPU merge/stitch remains authoritative. OpenCV 5.1.0 and LibRaw unchanged.
- Handheld HDR priority selected: 08e4ed5 strengthens strict-majority deghost consensus and rejects ambiguous reverse overlap mesh matches. Pair comparisons counted once; bounded scratch for up to 250 frames. This is an incremental improvement, not complete optical-flow or depth-aware reconstruction. Persistent moving subjects and unseen backgrounds remain limitations.

### CI snapshot for implementation baseline

- Personal mobile builds #60: queued (https://github.com/davlug3/hdrer/actions/runs/50175453069)
- iOS Build #3: queued (https://github.com/davlug3/hdrer/actions/runs/50175453074)
- Regression tests #551: success (https://github.com/davlug3/hdrer/actions/runs/50175453181)
- Android Build #57: success (https://github.com/davlug3/hdrer/actions/runs/50175453199)
- Portable native core #154: success (https://github.com/davlug3/hdrer/actions/runs/50175453186)

Host handheld regression and address/undefined-behavior sanitizer tests passed (leak detection disabled). Physical Android/iOS image quality, performance, thermal and GPU execution remain unverified.

### Next work

Continue CPU-based handheld alignment and moving-object removal: evaluate local alignment/optical-flow confidence, occlusion masks and robust reference selection on unequal-EV and imperfect handheld brackets. Then pursue depth-aware parallax and guided lateral capture with calibrated geometry and confidence checks. Add synthetic regression cases and real handheld datasets; preserve full-resolution float radiance and originals. Do not claim mirrorless-equivalent quality without measurements. GPU work resumed after this checkpoint.

## Native GPU stacking (2026-12-18)

GPU work resumed for Median, Lighten and Darken through `hdrer_stack_rows`. Android uses Vulkan with NDK glslc and iOS uses Metal. Eligible strips have 3–16 inputs and at least 8,192 pixels. Each backend reuses one buffer of about 9 MiB and checks a small result against CPU before enabling each mode. The kernel orders nonnegative float bit patterns and returns observed endpoints. CPU code averages the median pair in double precision. Unsupported inputs, contention and dispatch failures use the full-resolution CPU implementation.

HDR radiance reconstruction, RAW-specific merge loops, alignment and panorama blending remain on CPU. The existing exposure shader only affects inspection. Device execution and speed gains remain unverified.
