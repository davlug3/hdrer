# Flutter migration

The standalone root `android/` application is retired. Android builds now use `app/` exclusively. The original source remains in Git history; the standalone iOS application is retained for now. The acceptance gates below record the original migration plan, not a claim that device parity is verified.

Preserve core C++17 / OpenCV 5.1, Python reference, native Android and native iOS. Add app/ as the shared Flutter frontend. Build a shared native library on Android with the existing CMake project and export the C ABI; on iOS link the static core into the Runner and retain its FFI symbols. No network processing.

Acceptance gates:
1. Flutter analyze and widget tests.
2. Android ARM64 APK and unsigned iOS ARM64 build with verified native symbols.
3. Real native stage invocation, progress and cancellation, reopen and reset.
4. Calibration profiles, unordered import, export, diagnostics and cleanup parity.
5. Physical Android/iOS device tests, memory and elapsed-time measurements.
6. Only then consider retiring the native UIs.

Keep local uncommitted Android calibration work intact. The Flutter branch is independent.

Current status notes:
- Android ARM64 debug APK build and native library/LibRaw license packaging are configured and verified.
- Pro Camera RAW capture, Saved captures export/deletion, lens profile presets, and Process tab diagnostics are wired in `app/lib/`.
- iOS 16.0+ availability guards for photo dimension APIs are added in `app/platform/ios/ProCamera.swift`; full iOS CI/device validation and Android device stage/export checks remain in progress.

5-window UI & picker updates:
- Refactored `app/lib/main.dart` into 5 windows (**Projects**, **Import**, **HDR Merge**, **Stitch**, **Export**) with `OrganizeModal`, `PhotoEditView`, `PhotoViewScreen`, and `ProCamera` full-screen HUD + on-focus options.
- Configured `importPhotos()` with `FileType.custom` (`allowMultiple: true`) so multi-selection works across `jpg`/`jpeg`/`png` and supported RAW extensions.
