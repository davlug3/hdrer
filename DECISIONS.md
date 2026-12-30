# HDRer — Decisions

Records architectural and dependency decisions made during implementation, per `SPECIFICATION.md` §1.5, §1.6, and §29. This is a living document; new decisions are added here as they are made.

---

## Dependency pins

| Dependency | Version | Rationale | License |
|---|---|---|---|
| OpenCV | 5.1.0 | Spec §1.5 pins OpenCV 5.x; CI pinned to 5.1.0. Do not downgrade to OpenCV 4. | Apache 2 |
| LibRaw | 0.22.3 | Vendored in `mobile/vendor/libraw-src/`; `native/raw_decode.cpp` and Flutter RAW import use it. | LGPL / CDDL |
| Flutter SDK | >=3.8.0 <4.0.0 | `app/pubspec.yaml` environment constraint. | BSD-style |
| ffigen | (via Flutter SDK) | Dart FFI bindings in `app/lib/native/engine_bindings.dart` are generated from the C headers; regenerate after ABI changes instead of hand-editing. New symbols used only from Dart's `lookupFunction` fallback path (e.g. cancel token) do not require regeneration. | BSD |

## ABI decisions

- **ABI version:** `HDRER_CORE_ABI_VERSION = 1` (`core/include/hdrer/core.h`).
- **Pixel order:** explicit BGR interleaved, row-major, scene-relative linear float32 for the core merge primitive.
- **Buffers:** caller-owned, non-aliasing, valid for declared extents. Masks use zero = invalid, nonzero = valid.
- **Error model:** `hdrer_status` error codes (OK / INVALID_ARGUMENT / OUT_OF_MEMORY / NUMERIC_ERROR / UNSUPPORTED and, appended values-only without an ABI version bump, CANCELLED / ALIGNMENT_COHERENCE_FAILURE / ROTATION_DIVERGED / THERMAL_LIMIT / MEMORY_LIMIT / UNSUPPORTED_EXPOSURE_METADATA) with retrievable messages; no exceptions or C++ types across the boundary.
- **Startup negotiation:** implemented — Dart compares `hdrer_core_abi_version()` against the binding's expected version on first engine access and fails with a clear diagnostic on mismatch (`app/lib/native/engine.dart`).
- **Not yet implemented:** resumable jobs beyond stage-level checkpointing.

## RAW pipeline decisions

- LibRaw decode produces linear 16-bit with fixed camera daylight white balance, `no_auto_bright`, `adjust_maximum_thr=0`, `use_camera_wb=0`, `highlight=0` (no synthetic highlight recovery). This matches the existing `native/raw_decode.cpp` and the Flutter experimental RAW import.
- Linear DNG, ProRAW, reduced-resolution sRAW/mRAW, and multi-image RAW variants are out of scope for the initial RAW pipeline (`app/README.md`).
- Original RAW files are preserved; processing never modifies them (SPEC §37).

## Behavior validated against the Python oracle

The Python/Termux code is retained as a reference oracle (SPEC §1.6) and is not shipped. Host parity tests compare C++ engine output against the Python reference using numerical tolerances and exact mask/statistic checks.

Behaviors validated against the oracle:
- HDR merge rows (coherent BGR, response LUT, motion halo, coverage).
- Debevec response calibration (deterministic uniform-rank sampling; curve equality with NumPy-random sampling is not expected).
- RootSIFT registration, similarity/affine/homography selection, phase-translation fallback.
- Stack modes (average, majority, clean plate, add, lighten, darken, median, well-exposed, screen).
- RGBE/Radiance codec.

Behaviors intentionally changed or not yet ported:
- NumPy-random response sampling replaced with deterministic uniform-rank sampling (documented above).
- ECC, AKAZE, SIFT, optical flow, mesh warping: pending C++ port (Python reference exists; not yet in C ABI).
- Spherical/cylindrical projection, graph-cut/multiband composition: partial in C++; full Python engine not yet ported.

## Platform and deployment decisions

- Android target: arm64-v8a required; NDK cross-compilation.
- iOS target: ARM64 xcframework (device and simulator); user-managed signing/SideStore; no permanent free provisioning promise.
- No desktop Flutter build is planned unless added to `SPECIFICATION.md` (DESIGN.md §10.1).
- Cloud services are optional; core functionality works offline (SPEC §23, §37).

## 2026-12-18 — Execution and release decisions

- Native Vulkan/Metal processing was initially deferred. We retain transient Flutter GPU inspection and authoritative CPU processing with OpenCV 5.1.
- Independent Android/iOS CI workflows and per-platform prereleases on successful main builds; retain Actions artifacts and existing signing policy.
- Prefer direct GitHub changes and host/CI validation when Local Commander is offline. Hardware claims require physical testing.
- Handheld consensus selects a real observation with stronger strict-majority support; preserve preferred reference on tied leading support. Reject ambiguous correlation peaks in both directions for overlap mesh matching. Never synthesize an unseen background or silently reduce master quality.

## Native GPU stacking (2026-12-18)

GPU work resumed for Median, Lighten and Darken through `hdrer_stack_rows`. Android uses Vulkan with NDK glslc and iOS uses Metal. Eligible strips have 3–16 inputs and at least 8,192 pixels. Each backend reuses one buffer of about 9 MiB and checks a small result against CPU before enabling each mode. The kernel orders nonnegative float bit patterns and returns observed endpoints. CPU code averages the median pair in double precision. Unsupported inputs, contention and dispatch failures use the full-resolution CPU implementation.

HDR radiance reconstruction, RAW-specific merge loops, alignment and panorama blending remain on CPU. The existing exposure shader only affects inspection. Device execution and speed gains remain unverified.

## 2026-12-30 — Scorecard modernization (M0–M5, commit `375c73a`)

Implements `audit/00-executive-scorecard.md` across capture, core imaging, formats/color, performance/ABI, and diagnostics. Rules that changed or were clarified:

- **Language standard:** native core is now C++20 (`target_compile_features(... cxx_std_20)`, podspec `CLANG_CXX_LANGUAGE_STANDARD = c++20`). Vendored LibRaw stays C++17. No `-ffast-math`.
- **Cancellation:** atomic token (`hdrer_cancel_token_*`, `hdrer_project_run_v2`) checked at the same strip/tile checkpoints as the progress callback; cancelled runs return `HDRER_CANCELLED` and never publish a checkpoint. The `.flutter-cancel` file remains a Dart-side fallback for older libraries.
- **Telemetry:** every stage run writes best-effort `telemetry.json` (stage, status, elapsed ns, peak RSS via `VmHWM`/`getrusage`). It is diagnostics only and never affects checkpoint semantics.
- **Gyro prior convention:** `hdrer_gyro_prior_v1(reference, source)` returns the source→target homography; callers must pass target sidecar as reference and source sidecar as source. Divergent gyro (image homography disagrees beyond threshold) is reported and image alignment is retained — gyro never forces alignment. Rolling-shutter unwarp is applied per frame before matching.
- **Exposure schedules are ISO-normalized** (`seconds × ISO/100`) end to end, so mixed-ISO brackets are supported instead of rejected; RAW develop verifies each file against its own metadata.
- **Formats:** EXR gains a half-precision option (format 2) with `whiteLuminance`; RGBE v2 writer records `EXPOSURE`/`PRIMARIES`/`WHITE-POINT` and uses one deterministic power-of-two scale chosen by the caller (never silent clipping; per-pixel non-finite/negative remains an error). v1 RGBE writer stays byte-identical to the Python reference.
- **Primitives, not yet wired end-to-end:** Ultra HDR gain-map computation + XMP (`hdrer_ultra_hdr_*`; MPF/HEIF embedding is platform work), CCT-interpolated camera color (`core/src/camera_color.h`; LibRaw still owns RAW development color), deterministic semantic proxy stub (`hdrer_semantic_proxy_v1`, default off, not a neural model).
- **ZSL honesty:** both platforms report `zeroShutterLag: false`. Capture starts at shutter press by default (no countdown); the Dart Timer (0/2/5 s) is explicit-only. Android frames awaiting metadata pass through a bounded timestamp ring (`ZslRing`, capacity maxFrames+4) with drop accounting — this is not a pre-shutter frame ring.
- **Tone operators:** AgX-style log-domain sigmoid (method 6) and ACES fitted RRT/ODT scalar curve (method 7) added; local adaptation uses a fast bilateral grid (spatial × log-luminance bins). Display-only; masters unchanged.
- **Known baseline failures (not regressions):** `core/tests/photo_parity.py` mesh-warp comparison and Android-sandbox hard-link assumptions in `raw_project.py` fail identically at audit baseline `69d6a3f` on Termux. See `TESTING.md`.

## 2026-12-30 (addendum) — Deferred-item completion pass

- **ABI v2:** `HDRER_CORE_ABI_VERSION = 2` formalizes the appended statuses and token entry points; buffer contracts unchanged. Dart binding constant synced manually (ffigen regeneration pending at next Dart toolchain run); startup negotiation rejects mismatched pairs.
- **Mesh semantics:** `hdrer_mesh_compute` stores measured full flow and `hdrer_mesh_warp_rows` adds it to the caller global transform (zero field = global warp exactly, as `photo_mesh_test` enforces). The Python parity test now zeroes the field for its stated equality check and verifies the computed field aligns source-to-base under an identity global. The overlap coherence gate no longer counts strong zero-displacement matches as rejected tiles (that was zeroing controls on mostly-aligned pairs). Together these make `core/tests/photo_parity.py` pass in full (it failed identically at baseline `69d6a3f`).
- **NEON:** sharpness luma precompute uses NEON float4 groups on ARM (scalar fallback elsewhere); ordering tests are the parity gate.
- **Threads:** `hdrer_stack_rows` splits large strips (≥65,536 px) over at most 4 workers (or hardware concurrency); rows are independent, output is bitwise deterministic.
- **Ultra HDR assembly:** `hdrer_ultra_hdr_assemble_v1` builds SOI + APP1 `hdrgm` XMP + APP2 MPF + primary JPEG + gain-map JPEG (MPF offsets relative to the APP2 marker). Project export format 3 uses it (SDR base from the project development recipe, 4× gain map, 4-stop headroom, no LUT/ICC). Not yet validated against external readers/devices.
- **Camera color wiring:** RAW projects store `raw-camera-color.txt` (XYZ→camera matrix + D65 gains derived from LibRaw's calibrated matrix) and verify it across frames; pixels unchanged.
- **Semantic wiring:** chroma NR scales by center-pixel proxy label (skin 0.25, foliage 0.5, else 1.0).
- **Evidence:** golden-master synthetic merge recovers known radiance at 52.35 dB PSNR with exact masks (`golden_master_test`); cancel-token latency measured at 16.2 ms from cancel to stage-0 return on Termux (`cancel_latency_test.py`, synthetic fixture).
- **Still deferred (not verifiable in this environment):** true ZSL HAL capture, GPU buffer ring, persistent Dart isolate/`TextureRegistry` bridge, LiteRT/CoreML models, HEIF/AVIF gain-map pairing, iOS/Android device validation.

## 2026-12-30 (addendum 3) — Healing, AVIF, GPano, GPU context

- **Heal/clone spots** are Grade recipe v6 (marker 14 block): offset-sampled clone spots applied only by the single-photo editor on its linear buffer. They are not semantic inpainting and do not apply to project HDR merges.
- **AVIF gain maps** are an optional module (`HDRER_WITH_AVIF`, default OFF) using libavif when present; the stub returns `HDRER_UNSUPPORTED`. Not shipped in Android/iOS builds until libavif + AV1 encoders are vendored. Local Termux round-trip (encode → decode → apply gain map) passes.
- **GPano**: panorama PNG exports are stamped with equirectangular GPano XMP (`hdrer_png_insert_xmp_v1`); JPEG scrub/insert helpers are in `codec.h`. No 360 viewer yet.
- **GPU dispatch** already shares one device/buffer via `compute_context` (mutex, one-time parity self-test per mode, CPU fallback on any failure). A multi-buffer ring is deferred: submits are synchronous (wait-for-fence before reading results), so rotation would not overlap work.
- **Persistent Dart isolate / TextureRegistry** deferred: current per-stage `Isolate.run` + token cancellation is correct and tested; a persistent worker changes concurrency semantics and cannot be validated without a Dart toolchain/device here.
- **C2PA** not implemented: it requires a signing key/cert chain and trust infrastructure; emitting unsigned C2PA-like boxes would be a false claim. **LiteRT/CoreML** semantic models not implemented: no model artifacts or vendor deps in-repo; the heuristic proxy remains the only semantic path.
