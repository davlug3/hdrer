# HDRer Architecture

Target architecture for the Flutter-native professional imaging application, per `SPECIFICATION.md` §1. This document describes the intended state; see `FEATURE_INVENTORY.md` for what is currently implemented and `PROGRESS.md` for status.

---

## 1. Layering

The application is separated into four layers with strict one-way dependencies where possible:

```
UI (Flutter/Dart)
  v
Domain logic (Dart)
  v
Platform services (Kotlin on Android, Swift on iOS)
  v
Image-processing engines (C++20)
```

- **UI layer:** Flutter widgets, screens, navigation, overlays, theme tokens. No image-processing algorithms live here.
- **Domain layer:** Dart business logic — project model, processing pipeline, recipe handling, metadata model, task queue, settings. Strongly typed, testable without Flutter.
- **Platform services:** Camera, codec, and photo-library access behind a common Dart interface. Android: Camera2/CameraX, MediaCodec, MediaMuxer, MediaStore, Storage Access Framework. iOS: AVFoundation, VideoToolbox, Core Media, Core Image, Metal, PhotoKit, Files integration. Implemented via platform channels, Pigeon, or FFI as appropriate.
- **Processing engines:** C++20. No dependency on Flutter, Dart, or UI types. Buildable and testable standalone on a desktop host without a device or emulator.

Native implementations are used when Flutter abstractions introduce technical limitations (SPEC §1.2).

---

## 2. Engine boundary (C ABI)

The C++ engines are exposed through a **versioned C ABI**. The Dart FFI binding is the primary contract between app and engine (SPEC §1.3).

Rules:
- Dart bindings are generated from C headers (e.g. ffigen), not hand-maintained.
- ABI version is negotiated at startup; mismatch fails with a clear diagnostic.
- No C++ types, exceptions, or STL cross the boundary. Opaque handles, explicit ownership rules, and error codes with retrievable messages are used.
- Long jobs run off the UI thread (Dart isolates or native worker threads). The boundary supports progress reporting, cancellation tokens, and resumable jobs.
- Image data crosses the boundary by buffer or file handle, not by copying full-resolution frames through Dart objects.

Current ABI surface (`core/include/hdrer/`): `core.h`, `codec.h`, `photo.h`, `project.h`, `stack.h`, `rotation.h`, `rotation_solve.h`, `analyze.h`, `panorama.h`, `dng.h`, `gyro.h`, `ingest.h`, `merge_v2.h`, `sensor_profile.h`, `sharpness.h`, `ultra_hdr.h`, `semantic.h`. Cancellation is an atomic token (`hdrer_project_run_v2`, `HDRER_CANCELLED`) checked at engine strip/tile checkpoints, with the legacy `.flutter-cancel` file retained as a fallback in Dart. Each stage run also writes a best-effort `telemetry.json` (stage, status, elapsed ns, peak RSS) that never affects checkpoint publication.

---

## 3. Native build and packaging

- OpenCV 5.x (pinned to 5.1.0 for mobile and native CI), LibRaw, and other native dependencies are cross-compiled for Android (NDK; arm64-v8a required) and iOS (xcframework; device and simulator).
- Native binary size per ABI is tracked as a budget with a regression check (SPEC §1.5).
- Dependency versions, licenses, and build flags are recorded in `DECISIONS.md`.
- Engine results are verified identical (within documented tolerances) across host, Android, and iOS builds.

Existing build entries:
- `core/CMakeLists.txt` — desktop CMake build, Android/iOS cross-compilation, optional OpenCV 5.1 and LibRaw modules.
- `native/build.sh` — standalone LibRaw decode tool.
- `mobile/fetch-opencv.sh`, `mobile/fetch-libraw.sh` — dependency fetching with SHA-256 verification.
- `android/`, `ios/` — native project templates.

---

## 4. Data model

- **Scene-linear float32 radiance** is the internal working representation. HDR data is never prematurely converted to integer or display-referred color spaces (SPEC §11).
- **Explicit validity masks** accompany image data (zero = invalid).
- **Caller-owned buffers** cross the FFI boundary; no retained pointers, I/O, global mutable state, or exceptions across the ABI.
- **Original source files are preserved.** Processing writes to app-owned workspace or user-chosen export destinations; originals are never overwritten without explicit authorization (SPEC §21, §37).

---

## 5. Processing model

- Independently executable processing stages (SPEC §14): import/capture, metadata analysis, grouping, RAW preparation, alignment, merging, noise reduction, panorama registration, seam optimization, stitching/blending, color development, tone mapping, export.
- Stages can be executed, rerun, skipped, canceled, or resumed individually.
- Dependencies are tracked; only affected downstream results are invalidated when settings change.
- Intermediate results are cached to avoid unnecessary recalculation.
- Processing is bounded by strips or tiles; full-resolution intermediate storage remains under application control.

---

## 6. Deployment targets

- Android: signed APK, ARM64, personal deployment (user-managed signing), no mandatory store accounts.
- iOS: ARM64 IPA, user-managed signing/SideStore; no permanent free provisioning promise.
- Desktop host: headless CLI harness from the same C++ engine for regression tests and CI (SPEC §35.2); not a user-facing mode.
- Processing is offline; no cloud rendering; cloud synchronization optional (SPEC §23).
