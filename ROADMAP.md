# HDRer Implementation Roadmap

Phased roadmap derived from `SPECIFICATION.md` and the repository feature inventory (`FEATURE_INVENTORY.md`).
Each phase lists deliverables, dependencies, and acceptance criteria. Per SPEC §29, no feature is considered complete based on successful compilation alone; [D] features require physical-device validation recorded in `TESTING.md`.

The existing `docs/roadmap.md` (P0–P8) describes the Python/Termux reference state and remains valid for that lineage. This top-level `ROADMAP.md` governs the Flutter-native application and C++ engine per `SPECIFICATION.md`.

**2026-12-30 update (scorecard modernization M0–M5, commit `375c73a`):** capture safety (bounded RAW slots, focus/AE gating, gyro sidecars, atomic writes), sensor profile v2 + noise-weighted merge, exposure-normalized/gyro-verified registration, native DNG writer, EXR half + RGBE metadata, bilateral-grid local adaptation with AgX/ACES operators, C++20, atomic cancel token + stage telemetry, Ultra HDR gain-map and camera-color primitives are implemented. Still outstanding against the phases below: NEON/thread-pool/GPU-ring performance work, Ultra HDR file embedding, true zero-shutter-lag capture, camera-color wiring into RAW develop, full 360 closure, and iOS/device validation. See `README.md` “Known limitations” and `TESTING.md` for measured evidence and baseline failures.

---

## Phase 0 — Foundation & required documentation

**Goal:** Establish the mandatory spec documents and the correct FFI/ABI contract before expanding the engine or UI.

Deliverables:
- `ARCHITECTURE.md` — layering (Flutter UI / Dart domain / native services / C++ engines), engine boundary contract, build matrix.
- `DECISIONS.md` — pinned versions (OpenCV 5.1.0, LibRaw 0.22.3), ABI version 1, BGR order, scene-linear float32, licenses, build flags, validated-vs-changed behaviors vs the Python oracle.
- `TESTING.md` — test taxonomy ([H] host / [D] device), reference-device classes, regression dataset inventory, acceptance thresholds.
- `PROGRESS.md` — current implementation status, unverified [D] features, known defects.
- Regenerate Dart FFI bindings from C headers with ffigen (replace hand-maintained `app/lib/native/engine.dart`).
- ABI version negotiation at startup with a clear mismatch diagnostic.

Dependencies: none (blocks all later phases).

Acceptance criteria:
- `dart analyze` clean on `app/`.
- C++ core builds standalone on desktop host (no device/emulator) with `HDRER_SHARED=ON`.
- FFI bindings generated, not hand-written; startup negotiates ABI version and fails with a diagnostic on mismatch.
- `DECISIONS.md`, `TESTING.md`, `ARCHITECTURE.md`, `PROGRESS.md` committed.

---

## Phase 1 — Core engine: alignment & merging

**Goal:** Bring the C++ engine to parity with the handheld-bracket and multi-image-merge requirements of SPEC §8–§12.

**Completed:**
- Additional alignment methods: ORB, AKAZE, ECC registration, dense optical flow, automatic algorithm selection (`hdrer_register_pair_orb`, `hdrer_register_pair_akaze`, `hdrer_register_ecc`, `hdrer_register_optical_flow`, `hdrer_register_auto` in `core/include/hdrer/photo.h` / `core/src/photo.cpp`).
- Additional merge methods: Mertens exposure fusion (`HDRER_STACK_MERTENS`), sigma-clipped averaging (`HDRER_STACK_SIGMA_CLIP`), robust trimmed-mean (`HDRER_STACK_ROBUST`) in `core/include/hdrer/stack.h` / `core/src/stack.cpp`.
- ffigen-generated Dart FFI bindings regenerated (49 functions including all new alignment methods).
- ABI version negotiation at startup with mismatch diagnostic.
- C++ syntax verified with OpenCV 4 headers (OpenCV 5.1 required for full build).

**Remaining:**
- Mesh-based local warping (partial exists in `bracket_alignment.inc`, needs C ABI function).
- Multiscale alignment.
- MFNR, focus stacking merge methods.
- RAW pipeline: black/white level, bad-pixel, highlight recovery, lens shading, chromatic aberration, distortion correction.
- Parity tests against Python reference for new methods.

Deliverables (pending):
- Robust estimation + outlier rejection + multiscale + automatic algorithm selection.
- MFNR, focus stacking; document mathematical behavior, use cases, limitations per method (§10).
- RAW pipeline: black/white level, bad-pixel, demosaicing (via LibRaw), highlight recovery, lens shading, chromatic aberration, distortion correction (§8).
- Scene-linear float32 internal processing preserved; no silent normalize/clip/tone-map of additive results.
- Parity tests against the Python reference for every new alignment/merge method (numerical tolerances + exact mask/statistic checks).

Dependencies: Phase 0.

Acceptance criteria:
- Host regression tests pass for synthetic and real handheld brackets (shake, rotation, translation, mild perspective, moving objects, partial overlap).
- Each new merge method has a documented math/limitations entry and a host test.
- No silent HDR→SDR conversion; float32 radiance preserved through merge.

---

## Phase 2 — HDR & panorama

**Goal:** Complete HDR reconstruction and a robust panorama engine.

**Completed:**
- Extended merge rows (`hdrer_merge_rows_extended` in `core/include/hdrer/core.h` / `core/src/core.cpp`) with algorithm 3 (local deghost stub - conservative, keeps reference anchor for motion pixels to prevent halos) and extended statistics (highlight/shadow clipping counts, dynamic range stops, saturation fraction).
- Dynamic range estimation (`hdrer_estimate_dynamic_range` in `core/include/hdrer/core.h` / `core/src/core.cpp`) - estimates min/max/range stops from scene-linear HDR radiance output.
- ffigen-generated Dart bindings regenerated (52 functions including all new HDR methods).
- C++ syntax verified with OpenCV 4 headers (OpenCV 5.1 required for full build).
- 4 new Dart tests for ffigen bindings (extended stats struct, new stack modes, ABI version).

**Remaining:**
- Full local deghosting with spatial consistency gating (current stub is conservative).
- Dynamic-range estimation refinement with per-channel analysis.
- Saturation-aware merging.
- Panorama: equirectangular projection, full bundle adjustment (focal/distortion/translation), automatic focal calibration, full 360 pole-to-pole, multi-row, HDR panorama, mixed-exposure groups, handheld panoramas (§12).
- Manual correction of image placement, control points, seams, projection, cropping (§12).
- Per-angle and per-image overrides (§13).

Deliverables (pending):
- Full HDR: local + global deghosting, moving-object rejection, reference-frame selection, saturation-aware merging, dynamic-range estimation (§11).
- Panorama: equirectangular projection, full bundle adjustment (focal/distortion/translation), automatic focal calibration, full 360 pole-to-pole, multi-row, HDR panorama, mixed-exposure groups, handheld panoramas (§12).
- Manual correction of image placement, control points, seams, projection, cropping (§12).
- Per-angle and per-image overrides (§13): exposure correction, reference selection, exclusion, replacement, manual weights, crop, local masks, individual angle reprocessing.

Dependencies: Phase 1.

Acceptance criteria:
- Stitching synthetic multi-row and 360 datasets with connected coverage; reprojection and seam metrics within documented tolerance.
- HDR reconstruction of synthetic bracket sets with known ground truth; highlight/shadow preservation.
- Per-angle overrides honored; global defaults with per-angle/per-image overrides.

---

## Phase 3 — Processing workflow & editor foundation

**Goal:** Independently executable, cacheable processing stages and a usable non-destructive editor.

**Handoff follow-up completed (2026-12-17):**
- Render pipeline uses the five real native transactional checkpoints exactly once, including calibration and master generation. Existing project checkpoints resume from disk; explicit reruns invalidate the selected checkpoint and downstream results.
- Merge/Stitch UI exposes step-by-step processing, checkpoint status, confirmed rerun, resume-all and cancellation. Required native operations cannot be skipped independently. Export remains an explicit destination-based operation, not a fake completed render stage.
- Render cache keys distinguish geometry from color edits, reuse verified registration/calibration checkpoints across compatible render plans, reject truncated registration data, and invalidate the old cache schema.
- The editor persists all 34 fields in one shared serialization order. Native parser validates each row and preserves compatibility with prior 6- and 19-field projects. Curves, HSL, levels, warmth/tint, exposure, local contrast/detail, noise reduction, manual radial distortion, vignette, crop masks and rotation run on actual image data. Detail adjustments use bounded, mask-aware neighborhood samples. Crop is per-frame coverage exclusion on an unchanged canvas; requested rotation/distortion performs one resample.
- Editor presets, in-session copy/paste and undo/redo, and durable bounded adjustment history with restore are available. Originals remain immutable; the bitmap editor preview is approximate rather than a full native development preview.
- Validation: 69 Flutter tests, 5 host C++ smoke tests, 123 legacy Python tests; Android ARM64 native compilation/link with OpenCV 5.1.0 and LibRaw 0.22.3 succeeds. The geometry end-to-end parity test is added but needs execution with the host photo module or hardware. Desktop OpenCV source build failed due to WSL CMake resolving Windows MinGW codec headers. Static analysis still reports pre-existing generated-binding warnings and style diagnostics.

**Remaining for strict SPEC §14/15/33 acceptance (do not mark complete):**
- Split grouped native checkpoints into individually executable/cached spec stages (including standalone NR, panorama registration, seams, blending, color development, and tone mapping). Only five real checkpoints are independently actionable today.
- Full-resolution native editor preview, per-tone color wheels, manual perspective and automatic upright.
- Editable local/gradient/brush masks, Lensfun profile database and chromatic aberration correction; named virtual copies/snapshot comparisons.
- Full host photo-module parity, real-data regression and Android/iOS physical-device verification. Cross-compilation does not validate runtime quality.

Dependencies: Phase 2.

Acceptance criteria:
- Every applicable stage individually runnable, rerunnable, skippable, cancelable, resumable.
- Changing a setting invalidates only downstream stages; cached intermediates reused where valid.
- Editor applies adjustments in linear light; originals never modified.

---

## Phase 4 — Tone mapping, color management, viewer

**Goal:** Professional color pipeline and HDR-aware viewing.

Deliverables:
- Tone mapping: Reinhard, Drago, Durand, filmic curves, ACES-inspired, local (§16).
- Color spaces: sRGB, Display P3, Adobe RGB, Rec.709, Rec.2020, ACEScg; ICC profiles; HLG; PQ; LUT import/application (§16).
- Clear working vs output vs preview color-space distinction; preview tone mapping never modifies HDR source.
- Image viewer: pinch-to-zoom, pan, fit-to-screen, actual-pixel, HDR-aware display, histogram, focus inspection, pixel-value inspection, metadata inspection, individual channel viewing, clipping indicators, before/after, side-by-side, split-view, synchronized zoom/pan (§17).

Implementation checkpoint (2026-12-17): substantial host implementation.
- Six display operators; Durand-style range-weighted coarse-grid base/detail and local adaptive Reinhard are explicitly approximate. Native linear master remains unchanged.
- Six output primaries, linear EXR chromaticities, ICC-tagged 16-bit TIFF, matrix/TRC RGB ICC import and 3D .cube output/display LUTs. HLG/PQ (1000-nit target) signals are experimental, not verified HDR display or distribution mastering.
- Native-derived full-resolution sRGB proof, exposure, histogram, pixel inspection, metadata, channel/clipping/focus overlays, 1:1, split and synchronized side-by-side (original, previous output, intermediate angle renders).
- Pending: real Android/iOS HDR/wide-gamut surfaces, camera/input ICC and CLUT profile processing, complete EXIF tag coverage and real-device visual/performance testing. Flutter currently decodes a full image rather than tiled viewport streaming.

Dependencies: Phase 3.

Acceptance criteria:
- Round-trip color-space conversions verified (within documented tolerance).
- Preview and exported outputs respect selected working/output color spaces.
- Viewer interactions verified on host ([H]); [D] device validation deferred to Phase 9.

---

## Phase 5 — Camera, video, monitoring

**Photo hardware checkpoint (partial):** Android focus bracketing (JPEG or Bayer DNG): capability-gated manual lens positions (0 near, 1 far), fixed ISO/shutter and WB across the set, validates reported stationary lens state and target within half a percent of lens travel before each still, checks still metadata again, and preserves originals/sidecars even on incomplete capture. Focus-bracket folders are export-only until a real focus-stacking stage exists; they are not imported automatically or selectable as HDR angles. iOS focus bracketing not implemented. Both platforms expose native JPEG digital zoom using advertised range, reset to 1× each session; RAW is uncropped. Android optional hardware OIS uses advertised native modes, with requested and actual mode in sidecars; iOS does not advertise manual OIS. Device-level crop, lens quantization, settling and OIS verification pending.

**Checkpoint (partial):** Android photo/video standby: optional bounded 128-pixel SDR preview RGB readback (up to 2 Hz), RGB/luma histogram, luma waveform, RGB parade, vectorscope, false-color/zebra/edge maps, preview clipping and battery/storage/thermal telemetry. No extra camera output; polling pauses during capture/recording or when collapsed, pixel sampling suspends at severe Android thermal status. iOS reports battery/storage/thermal only, with explicit scope-unavailable reason. Scope values are approximate display-referred 8-bit codes, not RAW/HDR or calibrated sensor measurements. Maps are separate from viewfinder and never embedded. Device validation and further professional controls remain pending.

**Goal:** Professional capture with full hardware control and monitoring overlays.

Deliverables:
- Camera: aperture (where physically supported), metering modes, AE/AF/AWB locks, optical/digital zoom, physical camera and lens selection, optical/electronic stabilization (§2).
- Modes: focus bracketing, WB bracketing, HDR capture, exposure-fusion capture, panorama capture, focus stacking, MFNR, long exposure, light trails, interval, time-lapse, custom capture sequences (§3).
- Formats: HEIF/HEIC, TIFF, RAW+JPEG, RAW+HEIF, ProRAW, AVIF, OpenEXR capture, Radiance HDR, JPEG XL where encoders exist (§4).
- Video: AV1, RAW video, CBR/VBR, GOP/keyframe, codec profiles/levels, bit depth, chroma subsampling, HLG/PQ/Log, color primaries, shutter angle, anamorphic desqueeze, audio (mic gain, codec, sample rate, channels, bitrate), MKV container; whole-configuration validation (§5).
- Monitoring overlays: RGB/luminance histogram, waveform, RGB parade, vectorscope, false color, zebra, focus peaking, focus magnification, clipping indicators, exposure meter, electronic level, horizon, composition grids, frame guides, safe-area overlays, preview LUTs, audio meters, remaining time, battery/storage/thermal (§6). Overlays never embedded unless explicitly requested.

Dependencies: Phase 0 (capability registry), Phase 4.

Acceptance criteria:
- Capability registry (§7): dynamic detection of cameras, resolutions, codecs, frame rates, bit depths, HDR/Log, stabilization; unsupported controls disabled with reason.
- Video configurations validated as a whole; invalid combos rejected with nearest valid options.
- Monitoring overlays respect color space/transfer/signal range; [D] device validation on Android and iOS.

---

## Phase 6 — File management, media library, metadata, projects

**Goal:** Complete digital asset management.

Deliverables:
- File manager: folder nav, rename, copy, move, duplicate, delete, recycle bin, multi-selection, batch, search, filter, sort, conflict resolution, checksum, duplicate detection, storage analysis (§18).
- Media library: grid/list/thumbnail/filmstrip, albums, collections, smart collections, favorites, ratings, tags, color labels, search, metadata filters, RAW/HDR previews, video playback, thumbnail caching, virtualized lists, incremental indexing, SQLite (§19).
- Metadata: XMP, IPTC, GPS, codec info, bit depth, processing history; XMP sidecars; batch operations; no destructive RAW modification (§20).
- Projects: managed and referenced files, duplication, archiving, restoration, relocation, source-file relinking, version history, processing history, export configurations (§21).

Dependencies: Phase 5.

Acceptance criteria:
- SQLite catalog keeps source files and records synchronized; handles missing/renamed/relocated files.
- Original RAW files never destructively modified (sidecars used).
- [D] device validation of scoped storage (SAF/MediaStore/PhotoKit).

---

## Phase 7 — Import/export, backup, performance, task queue

**Goal:** Delivery formats, recovery, resource management, background jobs.

Deliverables:
- Import/export: camera roll, system share sheets, external storage, project archives, batch export, export presets, custom naming patterns, configurable destinations, metadata preserve/remove presets, output resizing/compression (§22).
- Separate export presets: scene-linear HDR, tone-mapped SDR, HDR display-referred, original RAW, high-bit-depth intermediate, web-ready, archival (§22).
- Backup/recovery: incremental local backups, project archives, backup verification, external storage backups, optional cloud sync, conflict management (§23).
- Performance: GPU acceleration where beneficial, memory-mapped files, multiresolution pyramids, configurable memory budgets, thermal monitoring (§24).
- Task queue: centralized queue, per-image progress, elapsed/ETA, CPU/GPU/memory/temp storage, logs, warnings/errors, cancellation/retry/prioritization/resumable (§25).
- No silent quality downgrade; user prompted when compromise is unavoidable.

Dependencies: Phase 6.

Acceptance criteria:
- Export presets produce correct formats; unavailable encoder → format disabled with reason, never substituted.
- Batch export reports per-item success/warnings/failures with retry.
- [D] memory/elapsed-time measurements on real Android hardware documented in README.

---

## Phase 8 — Output & delivery additions

**Goal:** Professional delivery formats and provenance.

Deliverables:
- Gain-map HDR export: Ultra HDR JPEG, ISO 21496-1 gain maps in HEIC/AVIF; gain-map scale, min/max content boost, HDR capacity range, base rendition tone mapping; verify on one Android and one iOS device (§34.1).
- Merged linear DNG export: correct color matrices, white balance, baseline exposure; opens in LibRaw and a reference DNG validator; pixel round-trip within tolerance (§34.2).
- Multi-layer OpenEXR: per-exposure/per-angle layers, named channels, metadata; optional deghost/weight/alignment-residual layers (§34.3).
- Panorama delivery: GPano XMP on equirectangular outputs, 2:1 aspect validation, built-in interactive 360 viewer, tiled deep-zoom export (§34.4).
- C2PA content credentials (user-controlled signing identity); metadata scrub presets (§34.5).

Dependencies: Phase 7.

Acceptance criteria:
- Linear DNG round-trips through LibRaw + validator.
- Ultra HDR JPEG verified on physical Android and iOS devices ([D]).
- GPano metadata validates 2:1 aspect on equirectangular output.

---

## Phase 9 — Capture automation, analysis, ML, pipeline

**Goal:** Advanced capture, culling, optional ML, and extensibility.

Deliverables:
- Calibration frame library (dark/bias/flat per device/camera/lens/ISO/exposure/temperature), master frames, bias→dark→flat application order, hot/dead pixel map (§30.1).
- Astro stacking: star detection/alignment by asterism/triangle matching, rotation-tolerant alignment, sigma/winsorized/linear-fit clipping, satellite/aircraft trail rejection with viewable maps, Bayer drizzle, background gradient extraction, display-only stretch (§30.2).
- ColorChecker profiling: DCP/ICC from ColorChecker target, delta-E per patch (§30.3).
- Intervalometer with exposure ramping (fixed/auto-metered/keyframes), deflicker, interval-drift logging (§31.1).
- Gyro-guided panorama capture (§31.2); remote triggers (volume key, Bluetooth HID, self-timer, watch remote) (§31.3); tethering PTP over USB host (Android) (§31.4); live merge preview (§31.5); simultaneous multi-camera capture (§31.6).
- Automatic grouping, frame quality scoring, stack quality report (§32).
- Healing/clone, film emulation (LUT+grain+halation, seeded), segmentation masks (§33.3–33.5), optional ML modules (§33.7).
- Versioned JSON recipes, headless CLI harness, plugin API (alignment/merge/tone-mapping via C ABI with capability descriptor), companion offload, system integration (intents/share/widgets), device capability report export, WebDAV/SMB export (§35).

Dependencies: Phase 8.

Acceptance criteria:
- Astro stacking synthetic star-field improves SNR by theoretical sqrt(N) within stated margin; trails rejected (§30.2).
- Intervalometer stays within documented exposure tolerance across a 2-hour device test (§31.1).
- Recipe re-run on identical inputs + engine version produces bit-identical output where deterministic, else documented tolerance (§35.1).
- Plugin registered via C ABI with capability descriptor builds UI controls from descriptor (§35.4).

---

## Phase 10 — Validation & release

**Goal:** Full acceptance gate and personal deployment.

Deliverables:
- Every feature has an automated host test or documented device test with device/OS/result in `TESTING.md` (§36).
- [D] features validated on physical Android and iOS devices; marked unverified in `PROGRESS.md` until then (§36).
- Regression dataset (tripod, handheld, moving, low-light, high-contrast, unequal EV, partial overlap, perspective, multiple RAW formats, large panoramas) with objective metrics (§28).
- Signed Android APK (personal signing), unsigned iOS ARM64 IPA for user-managed provisioning/SideStore (§1.5, AGENTS.md).
- Measure peak memory and elapsed time on real Android hardware before claiming Termux/Android compatibility; document known defects in README (AGENTS.md).

Dependencies: all prior phases.

Acceptance criteria:
- No feature described as complete based on compilation alone.
- [D] features all validated on hardware before release.
- Release checklist: original review/stage/export semantics preserved; offline core; no cloud rendering.

## Current execution priority (2026-12-18)

The phase roadmap above remains the long-term plan. Current approved work is CPU handheld HDR alignment and deghosting, followed by depth-aware parallax and guided capture. Native Vulkan/Metal stack acceleration has resumed. Please retain existing shader inspection. Continue GitHub/host-testable work without Local Commander. See `handoff.md` for implementation baseline and CI snapshot. Physical validation remains a separate acceptance gate.

## Native GPU stacking (2026-12-18)

GPU work resumed for Median, Lighten and Darken through `hdrer_stack_rows`. Android uses Vulkan with NDK glslc and iOS uses Metal. Eligible strips have 3–16 inputs and at least 8,192 pixels. Each backend reuses one buffer of about 9 MiB and checks a small result against CPU before enabling each mode. The kernel orders nonnegative float bit patterns and returns observed endpoints. CPU code averages the median pair in double precision. Unsupported inputs, contention and dispatch failures use the full-resolution CPU implementation.

HDR radiance reconstruction, RAW-specific merge loops, alignment and panorama blending remain on CPU. The existing exposure shader only affects inspection. Device execution and speed gains remain unverified.
