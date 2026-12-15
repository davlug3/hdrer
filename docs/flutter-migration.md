# Flutter migration

Preserve core C++17 / OpenCV 5.1, Python reference, native Android and native iOS. Add app/ as the shared Flutter frontend. Build a shared native library on Android with the existing CMake project and export the C ABI; on iOS link the static core into the Runner and retain its FFI symbols. No network processing.

Acceptance gates:
1. Flutter analyze and widget tests.
2. Android ARM64 APK and unsigned iOS ARM64 build with verified native symbols.
3. Real native stage invocation, progress and cancellation, reopen and reset.
4. Calibration profiles, unordered import, export, diagnostics and cleanup parity.
5. Physical Android/iOS device tests, memory and elapsed-time measurements.
6. Only then consider retiring the native UIs.

Keep local uncommitted Android calibration work intact. The Flutter branch is independent.
