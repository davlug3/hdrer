# HDRer — Testing

Test strategy and acceptance record, per `SPECIFICATION.md` §28 and §36. Python is retired: current CI runs native CTest and Flutter tests only. Historical Python references below are archived and are not supported validation gates.

Tags:
- **[H]** — verifiable on a desktop host using the regression dataset and headless harness.
- **[D]** — requires physical-device validation on Android and/or iOS.

Per §36, each feature has at least one automated host test or a documented manual device test (device, OS, result recorded here). [D] features stay marked unverified in `PROGRESS.md` until validated on hardware. No feature is described as complete based on successful compilation.

---

## 1. Test taxonomy

| Layer | Tooling | Examples |
|---|---|---|
| C++ engine | CTest (`core/tests/`) | smoke.c, stack_smoke.c, rotation_smoke.c, handheld_motion.cpp, sensor_profile_test.cpp, display_smoke.cpp, dng_writer_test.cpp, gyro_test.cpp, gyro_register_test.cpp, merge_noise_test.cpp, sharpness_test.cpp, sensor_ingest_test.cpp, codec_metadata_test.cpp, cancel_token_test.cpp, ultra_hdr_semantic_test.cpp, golden_master_test.cpp (20 suites total) |
| Dart (Flutter) | `flutter_test` | `app/test/` — capture plan, diagnostic log, lens profile, merge settings, raw formats, studio processing, studio theme, studio widget, video plan |
| Device | Physical Android + iOS | Capture, export, memory/elapsed-time, monitoring overlays, scoped storage |

Run the portable native suite:

```sh
cmake -S core -B build/core -DCMAKE_BUILD_TYPE=Release
cmake --build build/core --parallel
ctest --test-dir build/core --output-on-failure
```

Android CI additionally runs Flutter analysis/tests and an ARM64 build. Python parity scripts are retained only as migration references and are not executed by supported CI.

Per AGENTS.md, add synthetic and real-data regression coverage for every imaging change.

---

## 2. Regression dataset

A representative dataset must be built and maintained ([H] synthetic, plus real samples kept private outside the repository):

- Tripod captures
- Imperfect handheld brackets (camera shake, rotation, translation, mild perspective/parallax, subject movement, partial coverage)
- Moving subjects
- Low-light scenes
- High-contrast scenes
- Unequal exposure intervals
- Partial frame overlap
- Perspective changes
- Multiple RAW formats
- Large panoramas (multi-row, 360)

Thresholds are documented from representative data, not invented guarantees (SPEC §28, docs/automatic-workflow.md).

---

## 3. Test coverage by spec section

| Spec section | Coverage | Status |
|---|---|---|
| §1 Architecture / ABI | C smoke tests, FFI symbol checks | Partial |
| §2–§5 Camera / video / formats | `capture_plan_test.dart` (brackets, stacks, ISO sequences, validation) | Partial |
| §6 Monitoring overlays | None | Missing |
| §7 Capability detection | `SensorLimits` unit tests | Partial |
| §8 RAW decoding | `raw_formats_test.dart`, `sensor_profile_test.cpp`; end-to-end RAW project fixtures pending native coverage | Partial |
| §9 Alignment | `handheld_motion.cpp` and native synthetic transforms; legacy parity scripts excluded from CI | Partial |
| §10 Merging | `stack_smoke.c` and native CTest coverage | Partial |
| §11 HDR | native merge smoke tests; full image-fidelity fixtures pending | Partial |
| §12 Panorama | native geometry/rotation C++ tests; full panorama fixture coverage pending | Partial |
| §13–§15 Processing / editing | `studio_processing_test.dart`, `merge_settings_test.dart` | Partial |
| §16 Tone/color | None | Missing |
| §17 Viewer | `studio_widget_test.dart` (basic) | Partial |
| §18 File management | None | Missing |
| §19 Media library | None | Missing |
| §20 Metadata | `photo.h` EXIF parsing (no dedicated test yet) | Partial |
| §21 Projects | Workspace persistence in Flutter (manual) | Partial |
| §22 Import/export | Export path guards in `main.dart` (manual) | Partial |
| §23 Backup/recovery | Checkpoint resume (manual) | Partial |
| §24 Performance | None (device measurement pending) | Missing |
| §25 Task queue | `task()` wrapper (manual) | Partial |
| §26 UI/UX | Widget + golden tests (DESIGN.md §11.2) | Partial |
| §27 Platform | Builds only; device validation pending | Partial |
| §30 Calibration/astro | None | Missing |
| §31 Capture automation | None | Missing |
| §32 Analysis/culling | legacy `analyze.py` reference; native metadata/analyze parity pending | Partial |
| §33 Editing additions | `lens_profile_test.dart` (basic) | Partial |
| §34 Output/delivery | None | Missing |
| §35 Pipeline/recipes/plugins | None | Missing |

---

## 4. Device validation ([D])

All [D] features must be validated on physical hardware before being marked complete. Record device, OS version, and result here.

| Feature | Device | OS | Result | Date |
|---|---|---|---|---|
| — | — | — | — | — |

None recorded yet. `PROGRESS.md` lists [D] features as unverified until a row is added here.

---

## 5. Acceptance rules

- Compilation success is not proof of imaging correctness (SPEC §28).
- Every imaging change adds synthetic and real-data regression coverage (AGENTS.md).
- Peak memory and elapsed time are measured on real Android hardware before claiming Termux/Android compatibility or performance (AGENTS.md).
- Known defects and limitations are documented in `README.md` (AGENTS.md).

## Archived validation history — 2026-12-17

The dated Python reference test counts and native/Python comparisons in this section record historical runs only. They are not current CI gates and do not establish present native parity.

## Phase 3 handoff follow-up — 2026-12-17

- [H] Flutter test suite: 69 passed, including native-checkpoint order/cache reuse, failed stage behavior, serialization and saved adjustment history.
- [H] CTest portable host build: 5/5 passed, including the new edit parser, HDR headroom, curve channel selection, HSL hue, gamma and local-denoise regression.
- [H] Legacy Python reference suite: 123 passed using cached NumPy/OpenCV Python packages. Portable native/Python numerical parity passed (RGBE, exposure response, motion halo, masks, clipping and display exposures).
- Cross-build: Android ARM64, API 26, NDK 28.2.13676358, OpenCV 5.1.0 official SDK, bundled LibRaw 0.22.3, native shared library compiles and links. Does not establish device compatibility/performance.
- [H] New photo parity fixture checks 34-field crop/rotation on registered observations and preservation of frozen originals. Pending execution against host OpenCV 5.1 photo module.
- [D] Editor visual quality, camera, memory usage and hardware behavior pending.
- Desktop OpenCV 5.1 source build was attempted; the WSL CMake cache selected Windows MinGW OpenEXR/OpenJPEG headers, causing the imgcodecs compilation to fail. Portable CTest and the pinned Android SDK build are unaffected.

### Phase 4 — Display/color (2026-12-17)

- Host CTest: 6/6 passed. Portable display_smoke: six-space matrix round trips (absolute tolerance 1e-7), D65-to-D60 adaptation, known sRGB-to-P3 and HLG/PQ reference values, transfer round trips, LUT interpolation/malformed-size rejection, all six tone curves, legacy native Reinhard parity within two 16-bit codes, source immutability, generated ICC tag bounds and matrix/TRC import round trips, TIFF/EXR writer smoke.
- Android ARM64 native library compiled and linked with pinned OpenCV 5.1.0 and LibRaw 0.22.3. Cross-compile only.
- Flutter: 71/71 tests passed; analyzer reported no errors (lint/style and unused-binding warnings remain). Widget tests exercise actual-pixel and fit controls, metadata, comparison switching, linked zoom, and output transfer validation.
- Python reference: 123 tests plus native/Python parity. Extended photo_parity project integration checks six PNG proofs, histogram/mask count, pixel values, ICC/PQ/EXR output, no overwrite and unchanged master; this OpenCV-enabled desktop test is added but not executed (desktop OpenCV 5.1 build remains blocked).
- Real device HDR color accuracy, ICC compatibility with third-party software, visual local tone mapping quality, memory/time measurements and UI rendering on Android/iOS remain unverified.


### Scorecard modernization M0–M5 (2026-12-30, commit `375c73a`)

- [H] Native suite: **20/20 C++ tests pass under C++20** on Termux ARM64 (local harness builds `libhdrer_core.so` from all `core/src/*.cpp` and runs every `core/tests/*.cpp`): cancel_token, codec_metadata, display_smoke, dng_writer, golden_master, grade_noise, gyro, gyro_register, handheld_motion, merge_noise, photo_edits_smoke, photo_mesh, rank, sensor_ingest, sensor_profile, sharpness, ultra_hdr_semantic, rotation_smoke, smoke, stack_smoke. Golden master: 52.35 dB PSNR vs known radiance, exact masks, HDR headroom retained.
- [H] Python RAW pipeline (`core/tests/raw_project.py`) passes end to end on device except its hard-link assertions, which cannot hold where the Android sandbox denies hard links (verified: `ln` fails with EPERM on both `/data/data/com.termux/files/usr/tmp` and `$HOME`); the core correctly falls back to copies. A sandbox-relaxed copy was used for verification only; the repo test is unchanged.
- [D] Per-stage `telemetry.json` measured on real Termux hardware (synthetic 640×480 DNG bracket): register 2.2–2.5 s, calibrate ~2 ms, merge 45–59 ms, master 24–27 ms, preview 71–73 ms, peak RSS ~184 MiB. Synthetic small-frame numbers only — not a full-resolution camera claim.
- [H] `core/tests/photo_parity.py` now passes in full. Its baseline failure was root-caused: the test's equality check is stated for a zero field but ran with computed full flow (now zeroed explicitly, with a separate computed-field alignment assertion), and the overlap coherence gate counted strong zero-displacement matches as rejected tiles (controls were being zeroed on mostly-aligned pairs; fixed).
- [D] Cancel latency measured on device (`core/tests/cancel_latency_test.py`, synthetic RAW registration stage): **16.2 ms** from token cancel to run return (`HDRER_CANCELLED`, no checkpoint published). Still unverified: Flutter analyze/tests and Kotlin/Swift compilation in this environment (no Dart/Kotlin/Swift toolchains on Termux), iOS runtime behavior, camera capture latency/buffer-loss on physical cameras, Ultra HDR reader compatibility, and GPU performance (no claim made). NEON/thread-worker paths are covered by ordering/determinism tests, not timing claims.

### Camera tap metering + gyro guidance (2026-12-30, commits `0808a1d`/`6e4b245`)

- [H] Dart: `normalizedTap` clamping/rejection and `panoramaCue` progress/overshoot unit tests pass in CI (125 Dart tests). Android + iOS CI builds compile the Kotlin/Swift metering and gyro-poll code.
- [D] On-device checklist (pending user verification): tap preview center + four corners — sidecar `tapMetering` rect / `tapPoint` should track the tap quadrant and focus should visibly shift; rapid repeated taps must not crash (regression check for the touch-down crash fixed in `ba30923`); enable Bracket tab → Panorama gyro guidance, Reset yaw zero, rotate slowly — yaw readout tracks, step cue advances, overshoot warning fires past the target.
- [D] Reference-style camera chrome: top icon band (back/torch/grid/OIS/info/
  controls), parameter strip on the feed bottom (tap expands the matching tab),
  physical-lens zoom pill (only with ≥2 distinct rear logical cameras), flip
  button, mode pill opening the Manual/Av/Tv/Auto switch, circular shutter with
  frame-count badge and last-capture thumbnail; panel collapsed by default.
  Verify collapsed vs expanded layouts, corner taps, and landscape dock.
- [D] Manual exposure preview (fixed in `1942363` follow-up): in Manual mode the
  live preview must track ISO/shutter changes (brighten/darken immediately);
  long shutters (>100 ms) preview at the true exposure and update slowly.
  Av/Tv/Auto preview remains AE-driven.
- Mapping note: Android tap→sensor mapping un-rotates by effective display rotation but approximates preview center-crop; verify corner accuracy on device and calibrate if rects land systematically off.

### Exposure modes (Manual/Av/Tv/Auto) + AE snapshot (2026-12-30)

- [H] Dart mode migration/serialization and CI compilation (Android + iOS) covered by automated tests/builds.
- [D] On-device checklist: top segmented switch changes mode in Single; Manual + “Meter auto-exposure” fills ISO/shutter close to the metered values; Tv holds the requested shutter while ISO varies between bright/dim scenes (actuals chip shows metered values); Av is offered only with real aperture control, otherwise unavailable; bracket modes force Manual; rapid mode switching/tapping does not crash (regression check for the touch-down crash fix).
- Note: Android Tv frame-duration is a target on many HALs — verify actual shutter from the metered readout/sidecar rather than assuming CW.

### Phase 5 preview monitoring

- [H] `app/test/preview_signal_test.dart`: synthetic RGB/luma bins, waveform coordinates, vectorscope density, clipping, zebra, Sobel edge response and payload validation. CI pending at commit time.
- [D] Compare Android scopes with known grayscale/color chart, confirm no saved overlays, verify portrait/landscape preview maps, measure viewfinder latency and memory with panel open, confirm no readback during capture/recording and thermal suspension. iOS: verify telemetry and explicit unsupported scope state. No physical validation yet.


### Phase 5 photo controls

- [H] `app/test/capture_plan_test.dart`: focus positions preserve specified order, reject unavailable lens, non-finite, out-of-range, too-close and over-capacity sequences.
- [D] Android test on variable-focus lens and fixed-focus lens: verify stationary position and requested versus actual metadata for RAW/JPEG, including failed/incomplete sequences, export-only marker, AWB/exposure consistency and original retention. Verify OIS metadata OFF/ON and lack of unsupported setting. Android/iOS JPEG zoom: compare framing to 1×, verify metadata and lens consistency, check RAW output not cropped and session reset. iOS focus bracket and manual OIS unavailable. Physical validation deferred.


### Global resource monitor and controls

[H] Added CPU delta/resource formatting, concurrent activity lease and real slider double-tap/drag/disabled tests. [D] Verify CPU and RAM against Android/iOS profiler, storage against app volume; rotate, background/resume, keyboard, camera capture/recording, and ensure loading clears on completion/error/cancellation. Automated CI and physical validation pending at commit time.

### Verbose processing status

[H] Native status format parsing, missing/corrupt-sidecar handling, checkpoint/operation tracking, monotonic estimated progress and cancellation state covered by Flutter tests. [D] Run a full-resolution multi-angle handheld stitch with limited storage; verify angle/row/tile counts, elapsed time, delayed-update notice, cancellation, diagnostic logs and unchanged master dimensions and quality. No physical-device performance or stall diagnosis established by this change.

### Unified development controls

[H] Flutter recipe serialization/validation, legacy EV precedence, preview snapshot freshness and angle gain render versus registration keys; native display smoke checks validated absolute EV and tone, non-neutral tonal rendering, invalid recipe rejection and unchanged scene-linear input/masks. [D] Verify source/angle/panorama Develop selection, reset, different scopes, TIFF versus developed PNG, no merge rerun after display edits, local diagnostics, angle radiance effect in stitched EXR, cache reuse, storage failures and legacy project migration. Real-device image quality and preview latency are unverified. CI pending at commit time.

### Resource optimization

[H] Display smoke tests for bounded proxy size, missing coverage, immutable input, aspect ratio, passthrough for small source, and strided central-overlap detection. Existing native image/geometry regression suites remain enabled; mobile CI checks the additional native proof symbol. [D] Compare full-resolution old/new panorama pixel values and masks on planar and rotational wrap scenes, measure elapsed/peak RSS/storage/CPU/thermal on actual Android/iOS, test sampled clipping/histogram versus full-detail, 1:1 zoom, and comparison. Sampled proof is explicitly approximate; no physical-device benchmark yet.

### GPU live inspection

[H] Signed log16 zero/sign/range/quantization smoke test, native HGP1 packet bounds/coverage/non-overwrite tests in photo_parity, Flutter parser and tone gating tests, mobile shader asset compilation and iOS symbol check through CI. [D] Confirm shader compiles and actually uses GPU on Android Vulkan/OpenGL and iOS Metal, compare +/- EV drafts to native sampled proof, verify LUT/local/overlay/full-resolution fallback, cancellation/navigation/thermal memory, and measure time and GPU/CPU utilization. Native merge/stitch unchanged. Device validation deferred.

## 2026-12-18 — Handheld HDR and CI checkpoint

Baseline: `08e4ed5a61dc6a208c86626fe58f1aea0c4d46a4`.

[H] Native handheld regression covers moving-edge five-frame consensus, masked conflicting observations, 250-frame pair-count stress, adjacent peak shoulder acceptance and distant competing peak rejection. Address/undefined-behavior sanitizer tests passed with leak detection disabled.

- Personal mobile builds #60: queued (https://github.com/davlug3/hdrer/actions/runs/50175453069)
- iOS Build #3: queued (https://github.com/davlug3/hdrer/actions/runs/50175453074)
- Regression tests #551: success (https://github.com/davlug3/hdrer/actions/runs/50175453181)
- Android Build #57: success (https://github.com/davlug3/hdrer/actions/runs/50175453199)
- Portable native core #154: success (https://github.com/davlug3/hdrer/actions/runs/50175453186)

[D] Still required: actual handheld unequal-EV RAW/JPEG brackets, repetitive texture, occlusion and moving subjects; compare alignment residuals, ghost artifacts, detail and radiance against baseline. Verify Android/iOS release assets, installation/signing, full-resolution outputs, peak RSS, elapsed time and thermal behavior. No hardware GPU execution or native compute acceleration claim.

## Native GPU stacking (2026-12-18)

The host rank_test compares the shared kernel against scalar rows for 3, 4, 9 and 16 inputs, padded strides, nonzero offsets, missing coverage, partial tiles and values above unity. It also checks invalid input handling. Host and ASan/UBSan runs passed with leak detection disabled. The Vulkan CI job requires actual shader dispatch through a host ICD. On Android and iOS compare output floats and coverage against CPU, check backend availability and record latency, peak RSS and thermal behavior. Device results pending.
