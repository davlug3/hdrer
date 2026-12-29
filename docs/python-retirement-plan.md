# Python engine retirement plan

Status: migration planned; Python engine is not yet retired.

## Target architecture

- Flutter/Dart owns the Studio UI, workflow orchestration, progress and cancellation.
- Kotlin/Camera2 and Swift/AVFoundation own platform camera capture and capability negotiation.
- The C++ core is the only production computational-photography engine, exposed through the existing versioned C ABI/FFI.
- Python is temporary migration-only reference code. It must not be packaged in Android/iOS builds or invoked by the Flutter application.

## Non-negotiable preservation rule

Every existing supported processing capability must have a native implementation and regression coverage before its Python implementation is removed. Do not silently drop a workflow, reduce its output precision, or replace a robust algorithm with a lower-quality fallback just to complete retirement.

## Capability inventory and native completion work

| Capability | Existing Python reference | Native implementation to complete / verify |
|---|---|---|
| Import, metadata inventory, duplicate detection, grouping, thumbnails | `analyze.py`, `metadata.py`, `studio_worker.py` | Native metadata/import APIs, project inventory, grouping and bounded thumbnail decode |
| RAW decode and development | `raw_auto.py`, `native/raw_decode.cpp` | LibRaw memory pipeline, CFA/black/white metadata, linear development, DNG/RAW sidecar parity |
| Feature registration and reference ranking | `registration.py`, `raw_auto.py` | `core/src/photo.cpp`; SIFT/ORB, ECC and optical-flow mesh APIs exist. The mesh now requires full-proxy grid coverage and bilinearly interpolates node offsets. Remaining: exposure-normalized proxies, robust reference scoring, held-out mesh validation/fold-over guards, and AKAZE parity |
| Local mesh and optical-flow refinement | `meshwarp.py`, `localwarp.py` | Native residual mesh/flow with held-out validation, foldover/strain gates and cancellation |
| HDR radiance and exposure merge | `radiance.py`, `raw_auto.py`, `hdrer.py` | Native float radiance merge, clipping/highlight recovery, sensor noise profiles, ghost rejection |
| Stack modes | `stack_merge.py`, `stack_auto.py`, `denoise.py` | Native automatic consensus, temporal denoise, moving-object removal, clean plate and singleton handling |
| Planar/rotational geometry | `panorama.py`, `panorama_geometry.py`, `rotation_recovery.py`, `spherical.py`, `projection.py` | Native planar, cylindrical and spherical projection; rotation solve, leveling, closure and bounds validation |
| Seams and blending | `seams.py`, `multiband.py`, `tiles.py` | Native seam selection (including graph cut), multiband blending, bounded-memory tiled composition |
| Lens and photometry | `lens.py`, `focal_calibration.py`, `photometry.py` | Native calibrated lens distortion/vignetting, focal calibration and overlap photometry |
| HDR codecs and display | `rgbe.py`, `display_tone.py`, `live_preview.py` | Native RGBE/OpenEXR/TIFF/PNG/JPEG codecs, preview sampling, tone mapping and color-space transforms |
| Projects, checkpoints and diagnostics | `frame_store.py`, `checkpoint.py`, `stage_tracker.py`, `diagnostics.py`, `performance.py` | Native project lifecycle, atomic checkpoints, cancellation/recovery, scratch cleanup, stage timing/RSS/thermal telemetry |
| CLI/worker orchestration | `hdrer.py`, `studio_worker.py`, `workflows.py`, `auto.py`, `stitch_auto.py`, `stack_auto.py` | Flutter/Dart workflow orchestration over stable C ABI calls; no subprocess Python worker |

## Migration phases

1. **Inventory and contract:** map every Python public workflow and output to a native API contract. Record input constraints, metadata, output format, diagnostics, failure behavior and cancellation semantics.
2. **Native parity:** port missing algorithms into `core/` and required native dependencies into the Android/iOS build. Keep Python as an offline oracle only.
3. **Regression parity:** freeze representative input fixtures and expected metrics/outputs. Add C++ tests for image fidelity, geometry, masks, metadata, cancellation, malformed inputs and bounded memory. Replace Python parity scripts with native tests.
4. **Flutter integration:** route every user-facing workflow through Dart/FFI. Remove Python worker/process assumptions from the app and make all progress/cancellation asynchronous.
5. **Platform qualification:** run desktop CTest, Android ARM64 and iOS builds, Flutter tests, fixture quality tests, memory/latency benchmarks and physical-device tests.
6. **Python removal:** only after all exit gates pass, delete root Python engine modules, `tests/*.py`, Python parity scripts, `native/raw_decode.cpp` if superseded, Python dependency/setup scripts and Python CI jobs. Retain no Python runtime or pip dependency in the shipped product.

## Exit gates

- A native C++ API exists for every workflow and mode currently exposed by Flutter or documented as supported.
- Native tests cover deterministic synthetic cases and representative real-image fixtures, with documented numerical/visual tolerances.
- Output precision, metadata, orientation, coverage masks, diagnostics and fallback semantics are preserved.
- Android and iOS builds contain no Python interpreter, scripts, packages or Python subprocess invocation.
- CI builds/tests C++, Flutter, Android and iOS without installing Python.
- Memory ceilings, cancellation, scratch cleanup and thermal behavior are tested on target devices.
- No feature is removed as a shortcut. Do not tag a release until all gates pass.

## Platform development and validation status

- iOS implementation continues. Swift/AVFoundation capture, iOS app integration, and shared C++ support remain in scope; do not remove or defer source-level iOS development.
- All automated iOS CI triggers are temporarily deferred. The Flutter iOS and legacy native iOS workflows are manual-dispatch only, and the iOS ARM64 native cross-compile job is paused. Manual runs remain available when explicitly requested.
- Android CI and Android ARM64 native cross-compilation remain active.
- macOS portable-core parity remains active; it is a host-platform C++ test, not iOS validation.
- This is a CI scheduling deferral only, not a reduction in supported platforms or a waiver of the iOS exit gate. Resume iOS CI and device qualification before Python retirement or release.

## Current known gap

`core/README.md` explicitly describes the native module as not feature-equivalent to the Python reference. It identifies remaining work in RAW/project workflows, rotational projection, graph-cut/multiband composition, diagnostics and advanced registration/refinement. These are migration tasks, not approved feature removals.

## First native parity increment (2026-12-29)

- Fixed `hdrer_mesh_compute`: it previously nulled the caller-owned node buffer before validating it, making every call fail. The function now writes into the supplied `cols * rows * 2` float buffer.
- Corrected mesh proxy scale to the same `min(1, 1400 / max(width, height))` factor used by the native proxy builder.
- Fixed mesh-grid placement and sampling: require a step-spaced grid covering the proxy, clamp the final edge node, and bilinearly interpolate offsets instead of rounding to one node. Added regression coverage for undersized-grid rejection and spatially varying full-frame displacement.
- Added a C-ABI regression test using a translated 1600x900 image to verify the output buffer, node values, and proxy scale.
- This is a bug fix and a first refinement primitive, not completion of Python `meshwarp.py` / `localwarp.py` parity. Held-out validation and deformation fold-over/strain checks are still required.
