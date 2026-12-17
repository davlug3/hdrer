# HDRer — Decisions

Records architectural and dependency decisions made during implementation, per `SPECIFICATION.md` §1.5, §1.6, and §29. This is a living document; new decisions are added here as they are made.

---

## Dependency pins

| Dependency | Version | Rationale | License |
|---|---|---|---|
| OpenCV | 5.1.0 | Spec §1.5 pins OpenCV 5.x; CI pinned to 5.1.0. Do not downgrade to OpenCV 4. | Apache 2 |
| LibRaw | 0.22.3 | Vendored in `mobile/vendor/libraw-src/`; `native/raw_decode.cpp` and Flutter RAW import use it. | LGPL / CDDL |
| Flutter SDK | >=3.8.0 <4.0.0 | `app/pubspec.yaml` environment constraint. | BSD-style |
| ffigen | TBD | To generate Dart FFI bindings from C headers (SPEC §1.3). Not yet adopted; bindings are currently hand-maintained in `app/lib/native/engine.dart`. | BSD |

## ABI decisions

- **ABI version:** `HDRER_CORE_ABI_VERSION = 1` (`core/include/hdrer/core.h`).
- **Pixel order:** explicit BGR interleaved, row-major, scene-relative linear float32 for the core merge primitive.
- **Buffers:** caller-owned, non-aliasing, valid for declared extents. Masks use zero = invalid, nonzero = valid.
- **Error model:** `hdrer_status` error codes (OK / INVALID_ARGUMENT / OUT_OF_MEMORY / NUMERIC_ERROR) with retrievable messages; no exceptions or C++ types across the boundary.
- **Not yet implemented:** startup ABI-version negotiation with mismatch diagnostic; ffigen-generated bindings; resumable jobs beyond stage-level checkpointing.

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
