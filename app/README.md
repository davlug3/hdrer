# HDRer Flutter migration

The supported HDRer Studio application. Flutter/Dart owns the UI and workflow orchestration; the native C++ core owns image processing; Kotlin/Camera2 and Swift/AVFoundation own platform capture. Python is not part of the app runtime or build.

The Flutter studio uses a 5-window workspace architecture (**Projects**, **Import**, **HDR Merge**, **Stitch**, **Export**) paired with an **Organize** modal (with reviewed angle assignments and **Use groups**), a unified input and output editor (`DevelopDialog`), a photo viewer (`PhotoViewScreen`), and full-screen **Pro Camera** with a collapsible HUD and focus quick-options. Multi-select photo import uses `FileType.custom` with image extensions (`jpg`, `jpeg`, `png`) for standard workflows and RAW extensions (`dng`, `nef`, `arw`, `cr2`, `cr3`, `raf`) for RAW workflows. It supports explicit/organized angle imports, grouped HDR / rotational projects, SDR stacks, RAW Pro Camera capture (Camera2 on Android, AVFoundation on iOS), Saved captures management, calibrated lens profile presets, project reopening, stage progress, cancellation, and confirmed generated-stage resets.

Remaining: physical Android/iOS device validation (including real-camera RAW brackets, moving subjects, memory limits, and timing), iOS CI runner symbol verification, automatic photo grouping polish, additional tests, and signed release installation validation. Native project operations run in worker isolates. The cancellation marker belongs to the project and is cleared before/after a stage; when the native token ABI is present, `Engine.run` also creates an atomic cancel token (checked at engine strip/tile checkpoints, `HDRER_CANCELLED`) and `Engine.cancelRun` signals it, with the marker file kept as fallback. The native engine retains ownership of transactional stage publication.

Do not ship until device validation and feature parity. Flutter and package versions are provisional until the SDK resolves the dependencies and the lockfile is committed.

## Android installation without ADB

Use the **HDRer-Android-Release** artifact from the Flutter mobile migration
workflow. Extract the ZIP if needed and open `HDRer-Android-arm64.apk` in
Android's Files app. Enable **Install unknown apps** for the app opening the
APK if Android requests it. The APK requires Android 8.0+ and ARM64.
Future APKs built with the same signing key and increasing workflow run number
can update the release installation without ADB. Never substitute a debug APK.

The stable release package is `com.hdrer.hdrer_studio.release` (launcher label
HDRer), separate from the development package `com.hdrer.hdrer_studio`.
The first release installs alongside the debug app. Its private projects and
captures start empty; export existing work from the debug app before removing
it. Subsequent release updates normally preserve app data. Device security and
OEM installation policies still apply; use manual installation to validate.

The workflow uses repository secrets `HDRER_ANDROID_KEYSTORE_B64` (base64
PKCS12, alias `hdrer`) and `HDRER_ANDROID_KEYSTORE_PASSWORD` (same key/store
password). Save the original keystore and password in secure backups; never
commit them, rotate them casually, or generate new keys per run. The workflow
signs and verifies the APK against the pinned public certificate fingerprint, checks the package/version and ARM64 libraries,
and publishes its SHA-256 checksum. With no secrets, it publishes an explicitly
named debug artifact instead. Retain the same workflow for monotonic version
codes. Only use the signed release artifact for normal upgrades.

## Offline diagnostics

Tap the bug icon in the Studio app bar. Diagnostics show the latest 200 lines;
two rotating private files store up to 1 MiB of app history. Export a TXT report
through the system save picker, or clear the history without deleting projects.
Reports include version, platform, requested camera settings and sensor limits,
capture outcomes, native stage error statuses, stage duration and periodic
process RSS/peak RSS. No system-wide logcat, photo contents, automatic uploads
or network service. Error messages can still contain identifying details despite
best-effort redaction; inspect the report before sharing. Fatal native crashes
or OS process kills may not produce an error record; earlier flushed events
should remain. Actual sensor metadata and CPU utilization are not yet logged.

## Studio processing

- **Organize** uses capture sets, explicit angle names and native alignment for 2–24 JPEG/PNG inputs. Review unassigned frames, ambiguous matches and excluded duplicates. For unlabelled RAW brackets, assign the angles manually. Exposure labels are hints. The engine reads actual shutter times from the originals.
- **HDR Merge** creates a separate project for each angle. HDR is the default. Select an SDR stack explicitly for frames shot at one exposure. A completed result requires registration, calibration, merge, master and preview. Retry resumes an incomplete angle. Reopen a saved project to resume a frozen render.
- **Edit** stores exposure, contrast, highlights, shadows, warmth and saturation per input in edits.v1. The editor shows an approximate bitmap preview. Full-resolution rendering applies adjustments in linear light. Original files stay unchanged. Changes invalidate draft results while retaining earlier saved projects.
- **Stitch** needs at least two organized brackets. Reviewed brackets require all angle renders to be complete. Organized originals skip that review. Both rebuild the panorama from the input files with the saved adjustments and shared response, never from tone-mapped previews.

## Experimental RAW import

Enable **Camera RAW (experimental)** before importing the first angle. Pick original files using the document picker. Add each angle separately. Use one camera, fixed ISO and aperture, matching daylight profile and 2–16 exposures per angle. Vary shutter time for HDR. For an SDR stack, use one angle and identical shutter times. Automatic grouping remains limited to JPEG/PNG.

The picker accepts six extensions. The native engine checks the actual sensor layout and decoder after copying each original. Keep one format per project.

| Extension | Supported variant | Test source |
|---|---|---|
| DNG | Single-image Bayer | Synthetic shutter brackets |
| NEF | Nikon nikon_load_raw | Nikon D3S |
| ARW | Sony sony_arw_load_raw or sony_arw2_load_raw | DSLR-A200 (2271), ILCE-7SM2 (1080) |
| CR2 | Canon lossless_jpeg_load_raw | Canon EOS 20D, sample 1018 |
| CR3 | Canon crxLoadRaw | Canon EOS R6, sample 4659 |
| RAF | Fujifilm compressed X-Trans | Fujifilm X-S10, sample 4190 |

Linear DNG, ProRAW, reduced-resolution sRAW/mRAW, multi-image RAW and other decoder variants are outside this scope. Missing required metadata, inconsistent profiles, unavailable codecs or registration failures stop processing.

The decoder uses fixed daylight gains normalized for highlight headroom, AHD demosaicing for Bayer or three-pass X-Trans interpolation for RAF and a floating-point conversion to linear sRGB primaries. The registration proxy never feeds the merge. HDR excludes clipped observations and their surrounding interpolation footprint. Areas with no usable exposure remain masked and can appear black. Check the merge warning and shoot a shorter exposure if necessary. The merge reports negative channels set to zero. SDR stacks retain observed saturation and record per-frame display gamut adjustments in sdr-gamut.txt. Sensor data and a single full frame still need memory during development. Aligned float images and masks also require substantial temporary disk space.

Project checksums detect accidental changes to imported copies. A different decoder profile or changed file blocks reuse. Reimport originals into a new project in that case. Existing JPEG/PNG projects do not need LibRaw.

### Build and verify

Run `sh mobile/fetch-libraw.sh` from the repository root before configuring either Flutter runner. The build uses the [LibRaw 0.22.3 source archive](https://www.libraw.org/data/LibRaw-0.22.3.tar.gz), with zlib and without optional external RAW decoders. The script verifies SHA-256 and reads the upstream source list. Both mobile builds include the upstream notices.

For desktop testing use CMake options `-DHDRER_SHARED=ON -DHDRER_WITH_OPENCV=ON -DHDRER_WITH_LIBRAW=ON -DHDRER_BUNDLED_LIBRAW=ON`. Omit the bundled option to use pkg-config libraw_r. Keep OpenCV 5.1.

Run native C++ regression tests with `cmake -S core -B build/core -DHDRER_WITH_OPENCV=ON -DHDRER_WITH_LIBRAW=ON -DHDRER_BUNDLED_LIBRAW=ON`, then `cmake --build build/core --parallel` and `ctest --test-dir build/core --output-on-failure`. The historical Python RAW fixtures are not part of the supported test workflow; equivalent native end-to-end RAW fixture coverage remains in progress.

For the additional camera checks, substitute the matching original from [raw.pixls.us](https://raw.pixls.us/) using the sample ID above. Sony ILCE-7S sample 1582 lacks aperture data and tests rejection. The test verifies the file SHA-256 before decoding. It checks dimensions, decoder selection and the 95th percentile of absolute channel error on sampled midtones after daylight gain normalization. The threshold is 0.002 on a 0–1 scale. Samples remain outside the repository.

Real-camera DNG brackets, moving subjects, memory limits, iOS CI runner symbol checks and iPhone validation remain pending.

## Project storage

Imported originals are copied once into the private workspace. New render
projects and reusable committed registration buffers share immutable file
data through hard links when the filesystem supports them; otherwise HDRer
uses independent copies. Older project copies remain readable.

**Projects → Storage & cache** reports allocated file blocks, counting shared
inodes only once within the selected workspace. Clear render cache keeps
inputs, settings, merged radiance, masters and previews; it removes only the
reproducible full-resolution registration pixels of completed renders. The
optional low-storage mode does this after each successful render. Changing
merge or alignment settings may then require realignment; export and preview
development still work without the registration pixels.

Storage preflight estimates additional space per remaining checkpoint.
Actual panorama dimensions and encoded output sizes are unknown before
alignment, so the estimate is advisory. Native allocation checks still apply.
No image resolution or radiance precision is reduced.

## Android background processing

Start Analyze, Merge, Stitch, Resume, or Develop while HDRer is visible.
An ongoing foreground-service notification shows progress and opens HDRer
when tapped. You can press Home, switch to another app or lock the screen;
the same Flutter engine is retained if Android recreates the Activity.
A partial CPU wake lock is held only while the user-started job is running,
with a six-hour safety bound; the service and lock are released on completion,
failure or cancellation. Allow Android notification permission to see progress
in the notification drawer (render protection does not require permission).

Do not force-stop HDRer or explicitly stop its foreground service. Android
may still terminate the process under severe memory pressure, thermal/OEM
restrictions or service time limits. Android 15+ media-processing services
have a system time budget (normally six hours in 24 hours). If interrupted,
HDRer preserves completed checkpoints and restores the saved workspace on
relaunch; resume to continue. Background rendering is not yet supported on iOS.

Device verification: start a long RAW render, switch apps and lock/unlock the
screen, then return via the notification. Verify checkpoint progress continues,
the final result opens, and the ongoing notification disappears on completion,
failure and cancellation. Repeat with notifications denied and with Activity
recreation. Compare completed output to a foreground render.

## Angle thumbnails and batch merge

The Merge screen shows every source frame in each angle. Tap a thumbnail to
inspect the original; RAW thumbnails are approximate, at most 320 pixels on
the long edge, decoded one at a time, and held in a bounded memory cache.
A raw thumbnail never replaces the full-resolution rendering input. Thumbnail
work pauses during render jobs and temporary files are removed after decoding.

**Merge all** completes pending angles sequentially with one Android background
processing lease. Already merged angles are skipped, each completed angle is
saved before the next starts, and the batch stops on cancellation or error.
Resolve the error and tap Merge all again to resume pending angles. Turn off
one-checkpoint-at-a-time processing before starting a batch.

## Non-destructive editor (0.1.6)

Use Import → Edit to develop one image, then Apply to save the recipe in the
workspace or Save & export to write a new full-size 16-bit sRGB PNG. Original
shows the source. The same input adjustments apply to each photo before blending.
Re-merge the affected angle after editing. Older input corrections are retained
as a base until Reset all. Previously standalone edits now affect future merges.
Registration and motion classification still use ungraded observations.
The crop mask excludes samples and appears black in individual PNGs.
Use Develop on an angle or panorama, or Export → Edit output, for the saved
PNG and color-managed TIFF. Output adjustments leave linear EXR and masters
unchanged. Angle radiance gain is a separate pre-stitch control.

The editor offers levels, free RGB and master curve points, channel
gain and isolated grayscale inspection, six interpolated HSL ranges, tone
mapping, white balance, vibrance, detail, denoising, dehaze and vignette.
The compare button toggles the last saved look. Double-tap sliders to reset.
A proxy up to 1024 pixels is used for inspection. Spatial detail, RAW demosaic
and local tone mapping may differ at full resolution. SDR tone mix does not
recover clipped highlights. Standalone JPEG/PNG assumes sRGB, outputs RGB
without alpha or metadata, and supports up to 64 MP. Full-size export needs
scratch space for the float working image plus PNG output. Editor device
performance, memory ceilings and visual parity still need hardware validation.

## Presets and numeric entry (0.1.7)

Tap a value beside an adjustment and enter a number in the displayed units.
A typed value can expand the normal drag range. Exposure allows ±24 EV,
angle gain ±16 EV and gamma 0.001–100. The renderer still rejects invalid
numbers, reversed levels and crop masks outside the canvas. Extreme settings
can clip colors, amplify noise or distort alignment. Double-tap a slider
to restore its default.

Open the bookmark in Edit or Develop to save, recall, replace or delete named
presets on this device. Presets include all development controls. Geometry
and legacy base corrections transfer between input photos, and radiance gain
transfers between angles. Applying a preset can be undone before Apply.
Merge presets separately store the algorithm, alignment, motion tolerance
and feathering. Preview-only settings do not affect the saved recipe.

## Android still capture

For RAW exposure brackets, select a rear camera with manual sensor and RAW
support. The app submits 2–7 tagged still requests as one Camera2 burst.
The Exposure tab has an optional OIS toggle on lenses with both modes
and result reporting; the choice applies to preview and capture. Lenses
without OIS can bracket too. Video stabilization is explicitly disabled
when the control is supported. Autofocus locks before the burst unless
the lens has fixed focus or a manual distance was selected. All requests
use fixed ISO and manual shutter times, plus AWB lock or a fixed white
balance preset. Cameras without AWB lock require a fixed preset.
Slider drags stay in the control; scroll from outside slider tracks.

The app rounds EV offsets to the camera compensation step and clamps them
to its index range when supported, then clamps times to sensor and frame
duration limits. The UI shows the planned shutter times. Duplicate exposures
are rejected. With no AE compensation range, only manual sensor limits apply.
Focus stacks still wait for lens movement between shots.

The RAW ImageReader allows nine acquired images (seven plus two spare).
The camera handler matches sensor timestamps. One background writer saves
DNGs and JSON, then Flutter receives paths in bracket order. Unmatched buffers
expire after the exposure budget plus 15 seconds. Closing drains queued writes
before releasing the reader. Buffers can require substantial camera memory.
Actual OIS, focus, burst timing and peak memory need physical device testing.

## Local editing and batch presets (0.1.9)

Tap a numeric value to type or reset it. Each control has its own full-width track.
Curves support up to 16 knots per channel. Tap to add or select, drag to adjust,
or enter exact input and output coordinates. Existing five-point curves keep
their original linear interpolation until edited.

Masks offers 12 layers per recipe. Position radial and linear gradients on
the photo, restrict a selection by luminance or hue, or paint and erase with
a feathered brush. Turn off Position or Paint to pan. Red coverage is only
shown in the editor. Brushes store up to 2,048 normalized dabs per layer,
rasterized to a 512-square coverage map. Masks use relative frame coordinates,
not subject tracking. For HDR inputs, adjustments are evaluated on registered
observations. The reduced preview can differ from the final merge.

Import → Batch presets copies from a preset or edited shot to selected photos
or angles. Selected sections replace existing values. Strength is relative to
neutral, with geometry and legacy input settings copied exactly if selected.
Masks and geometry are excluded by default. Use Undo immediately after applying.
Only affected angles need to be merged again. Older apps cannot read recipes
with new curve points or masks.

## HSL qualifier (0.1.10)

Open Masks → Add mask → HSL qualifier. Choose Pick color, then tap the
photo. Add sample widens the existing ranges along the shortest hue arc.
Sampling reads the clean, reduced sRGB preview after global settings and
before any local corrections. Neutral samples open the whole hue range.
Refine hue, saturation and HSL lightness using their independent softness
controls. Matte displays white for selected pixels, gray for partial coverage
and black elsewhere. Clean black and Clean white tighten the key. Matte
gamma adjusts intermediate weights. Use Limit to window to intersect the key
with a rotated, feathered ellipse or rectangle. Inversion stays inside that
window. Result hides the preview overlay. Local hue shift and the other
local controls affect just the selected pixels. The picker and matte never
appear in exports. The window uses fixed image coordinates without tracking.
Older builds cannot read recipes containing an HSL qualifier.
