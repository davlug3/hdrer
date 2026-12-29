# Legacy native mobile reference

Android has been retired; the following workflow descriptions are historical and do not describe Flutter feature support. For current mobile builds see [the root README](../README.md).

Android and iOS share the C++ engine in core/. These are experimental single-angle HDR and planar multi-angle panorama applications, not yet feature-equivalent to the Python application.

## Build

The [legacy native iOS workflow](../.github/workflows/mobile-apps.yml) downloads pinned OpenCV 5.1.0 SDK archives from the official release and checks their published SHA256 hashes, then builds an unsigned iPhone/iPad IPA. GitHub Actions artifacts require repository access and may expire. Download and retain builds that you want to keep.

iOS (macOS, Xcode, XcodeGen):

```sh
sh mobile/fetch-opencv.sh ios
cd ios
xcodegen generate
xcodebuild -project HDRer.xcodeproj -scheme HDRer -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

## Personal installation

- Android: install the debug APK on an ARM64 Android 8+ device after allowing installation from the chosen source. A stable personal signing key is required for reliable updates across CI builds. CI debug signing keys may differ; uninstalling can delete project data, so export important results first. No Play account required for this build.
- iOS: the unsigned IPA must be signed using an appropriate personal provisioning workflow (for example SideStore or Xcode). Free provisioning typically requires refresh every seven days. No permanent free native signing is promised. The package is not installable as-is. iOS 16+ target; actual device/signing compatibility must be tested.

## Current workflow

Use Add angle to select 2–16 compatible 8-bit JPEG/PNG exposure brackets for one viewing direction. Repeat for each overlapping angle; up to 16 angles and 64 photos total. Remove incorrect groups before creating the project. Select Create HDR project for one angle or Create planar panorama for multiple angles. Draft copies are temporary and are not recovered after an app restart; originals are never modified. Required EXIF shutter, aperture, ISO, make and model must be available. Normal orientation only. Choose calibrated Debevec (estimated from the first angle and shared across all angles) or standard inverse sRGB for the new project. The merge/stitch stage performs planar overlap matching, HDR merge and feather composition. Run stages one at a time or run all remaining stages. Cancel at stage/strip boundaries, rerun completed stages with confirmation, inspect the thumbnail, and export the original-resolution RGBE master or 16-bit PNG. The last active project is restored on restart. Earlier projects are retained and can be reopened from Projects and storage. The browser shows logical file sizes and available storage. Clear generated files resets the current project, deleting processing intermediates and local results only after confirmation; imported source copies remain. Export important results before cleanup. No internet permission or processing backend is needed at runtime; OS document providers may access cloud files at the user's request.

Keep the app open during processing. Foreground services, iOS continued processing, resource telemetry, live per-stage diagnostic comparisons, spherical/cylindrical projection, multiband seam blending, RAW, more codecs, project renaming/deletion, production signing and physical-device validation remain future milestones. Do not treat compile-only CI as proof of runtime stability or image quality.

## Experimental SDR photo stacking

Choose Average / noise reduction, Majority consensus, or Clean plate before importing one group of 2–16 equal-exposure, same-size JPEG/PNG photos with compatible EXIF. Run the five saved stages and export the 16-bit SDR PNG master. Existing HDR projects retain their HDR export. Consensus is not semantic object detection; persistent occlusions can remain. Fixed tolerance and simple averaging are experimental and not yet equivalent to Python. Native UI/device validation is pending.

Automatic import now suggests groups for up to 24 unordered photos. Exact byte duplicates are excluded from the draft; originals remain. Review and move photos between groups before creating a project. Singletons must be moved or removed. Android shows sampled thumbnails; iOS currently lists photo indices. Multi-angle geometry still requires review. Device validation pending.

Both mobile apps now show review thumbnails and display the analyzer's explicit HDR, panorama, stack or manual-review recommendation. The panorama suggestion requires verified connected proxy geometry; final full-resolution processing still independently verifies geometry. The legacy iOS workflow publishes an unsigned IPA and SHA256SUMS; Flutter Android releases are independent. Existing releases are preserved.

Partial spherical/cylindrical HDR: select the projection in a new HDR project, enter calibrated focal pixels / encoded width, and add at least two bracket groups. No automatic focal estimation or planar fallback. HDR output and stage controls are unchanged. Physical-device and real-photo validation pending.

Leave the rotational focal ratio blank to request experimental automatic focal calibration. Unobservable or inconsistent geometry fails explicitly; manual calibration remains available. Same lens/framing and near-pure rotation required.

Experimental rotational projects can now produce a periodic 360-degree horizontal canvas when the estimated camera footprints pass continuous-ring coverage checks. Missing pixels remain masked. Pole-to-pole coverage is not supported; real 360 capture testing remains pending.

The standalone Android app is retired. Use the [Flutter Android workflow](../.github/workflows/flutter-mobile.yml) and root README for Android builds.
