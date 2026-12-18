# HDRer

Offline HDR merging, panorama stitching and multi-frame photography for imperfect handheld captures. Flutter mobile app for Android/iOS, with a native C++ processing core and a separate Python CLI/local web Studio.

## Features

- HDR merge and HDR panoramas from exposure brackets; scene-linear output rather than silent SDR conversion.
- Photo stitching and stack merging for noise reduction and moving-object removal.
- JPEG/PNG and supported RAW inputs; automatic grouping, alignment, motion rejection and coverage masks.
- Non-destructive workspaces, resumable renders, previews and HDR/SDR exports.
- Vulkan (Android) and Metal (iOS) compute paths for selected stacking and encoded-image HDR operations, with CPU fallback.

**Status:** Experimental. Physical-device GPU execution, performance and real-camera quality remain unverified. RAW merging, panorama geometry/blending and motion-aware consensus remain CPU-based. Strong parallax and persistent moving subjects may cause artifacts.

## Download

[GitHub Releases](https://github.com/davlug3/hdrer/releases) · [Build status](https://github.com/davlug3/hdrer/actions)

Android APKs can be installed directly; iOS unsigned IPA builds require signing before installation.

## Build Android (ARM64)

The Flutter project in `app/` is the only Android application. The former standalone root `android/` project is retired.

Requires Flutter stable, Python 3, JDK 17, Android SDK command-line tools and a shell (Linux/WSL).

```sh
git clone https://github.com/davlug3/hdrer.git
cd hdrer
sdkmanager "ndk;27.2.12479018" "cmake;3.22.1"
sh mobile/fetch-libraw.sh
sh mobile/fetch-opencv.sh android
cd app
flutter create --empty --platforms=android --org com.hdrer --project-name hdrer_studio --no-pub .
python3 platform/configure.py android
flutter pub get
flutter build apk --debug --target-platform android-arm64
```

Output (relative to `app/`): `build/app/outputs/flutter-apk/app-debug.apk`.

For subsequent builds, pull changes and rerun the dependency/configuration steps as needed. For a release build, replace `--debug` with `--release` and configure signing for distribution. CI uses persistent signing secrets when available; otherwise it produces a debug APK.

## Build iOS

Requires macOS, Xcode, CocoaPods, Flutter stable and Python 3. From the repository root:

```sh
sh mobile/fetch-libraw.sh
sh mobile/fetch-opencv.sh ios
cd app
flutter config --no-enable-swift-package-manager
flutter create --empty --platforms=ios --org com.hdrer --project-name hdrer_studio --no-pub .
flutter pub get
if [ ! -f ios/Podfile ]; then
  flutter build ios --config-only --no-codesign
fi
python3 platform/configure.py ios
flutter build ios --release --no-codesign
```

Output: `app/build/ios/iphoneos/Runner.app` (relative to repository root). Sign with your Apple development/distribution credentials for device installation.

## Build with GitHub Actions

With authenticated GitHub CLI and repository access:

```sh
gh workflow run flutter-mobile.yml --ref main
gh workflow run flutter-ios.yml --ref main
gh run list --limit 5
```

Successful main-branch workflows publish artifacts to GitHub Releases. Android and iOS builds run independently.

## Python Studio (Termux)

```sh
pkg install git
git clone https://github.com/davlug3/hdrer.git
cd hdrer
sh setup.sh --storage --start
```

Open the localhost URL printed by the launcher. For RAW support add `--raw`; for subsequent launches use `sh start.sh`. See the workflow reference for CLI commands and troubleshooting.

## Documentation

- [Workflow reference](docs/workflow-reference.md) — detailed usage, CLI, quality settings and limitations.
- [Architecture](ARCHITECTURE.md) · [Specification](SPECIFICATION.md) · [Feature inventory](FEATURE_INVENTORY.md)
- [Progress](PROGRESS.md) · [Roadmap](ROADMAP.md) · [Testing](TESTING.md)
- [Handheld brackets](docs/handheld-brackets.md) · [Computational photography](docs/computational-photography.md)
