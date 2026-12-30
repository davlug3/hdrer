# HDRer

HDRer is a local computational-photography application. The supported product is the Flutter Studio: Dart owns the UI and workflow orchestration, the native C++ core performs image processing, and Kotlin/Camera2 and Swift/AVFoundation handle capture.

**Python is retired as a production engine.** Python is not installed or invoked by the supported build and CI workflows. Historical Python algorithms and parity scripts remain in the repository only as migration references until equivalent native regression coverage is complete. Do not use the legacy Python CLI or Termux setup scripts for supported HDRer workflows.

## Supported workflows

- **HDR Merge:** align and merge exposure brackets into a scene-linear HDR master.
- **HDR Stitching:** merge exposure brackets per angle, then compose the HDR panorama.
- **Photo Stitching:** align ordinary overlapping JPEG/PNG views and export SDR panoramas.
- **Stack Merge:** combine repeated exposures for noise reduction, consensus, moving-object removal, and clean-plate workflows.
- **Pro Camera:** capture RAW brackets using Android Camera2 or iOS AVFoundation.
- **Develop and Export:** edit images and export supported SDR/HDR formats.

The Studio keeps processing local. Imported originals are copied into an app-owned workspace; source files are not modified.

## Build and validation

Use the Flutter app in `app/`. See [Flutter Studio setup and workflows](app/README.md), [testing](TESTING.md), and [architecture](ARCHITECTURE.md).

Portable native tests:

```sh
cmake -S core -B build/core -DCMAKE_BUILD_TYPE=Release
cmake --build build/core --parallel
ctest --test-dir build/core --output-on-failure
```

Android builds and Flutter tests run in the **Android Build** GitHub Actions workflow. The **Portable native core** workflow validates desktop C++ builds and Android ARM64 cross-compilation. iOS CI remains manual-dispatch only while iOS implementation continues.

Do not tag a release until native feature parity, automated validation, and physical-device qualification are complete.

See [the Python retirement and native parity plan](docs/python-retirement-plan.md) for the remaining migration gates.


1. Ingest: validate files, extract EXIF exposure/ISO/aperture/orientation, explicit override, deterministic bracket grouping, LibRaw linear RAW development, ICC handling.
2. Register brackets: exposure-tolerant MTB plus subpixel refinement, valid masks, local motion detection and deghosting.
3. Reconstruct scene radiance: calibrated response (Debevec/Robertson) for encoded inputs; noise/saturation-aware linear merge for RAW. Use a shared response across compatible bracket groups. Exposure fusion (Mertens) is an optional SDR mode, never labeled as true HDR.
4. Solve panorama geometry using mid-exposure proxies: SIFT, outlier-resistant matching, global bundle adjustment, lens distortion and spherical/cylindrical projections. Reuse the same geometry for linear HDR data and masks. Initial planar homography chaining is deliberately limited.
5. Composite: float32 radiance through warping and blending, outlier-resistant overlap gains, seam optimization and float multiband blending; never feed HDR radiance through the standard integer panorama blender. Preserve valid masks, scene-relative scale and highlight values above 1.0.
6. Output: float/half EXR and RGBE HDR (RGBE with header metadata and deterministic exposure scaling), global natural tone mapping to 16-bit TIFF/PNG or JPEG; Ultra HDR gain-map computation exists in core (file embedding pending); GPano later.
7. Resource control: proxy-resolution geometry, tile/stream full-resolution rendering, bounded memory and threads, resumable jobs, explicit progress and failure diagnostics. No silent downscaling or overwrites.

## Roadmap

See [the professional quality roadmap](docs/roadmap.md) for P0–P8 deliverables, acceptance gates, and current implementation status.

## Known limitations

- **Zero-shutter-lag capture is not claimed.** Both platforms report `zeroShutterLag: false`. Capture starts at shutter press (no default countdown; the Timer is explicit-only), and frames pass through a bounded timestamp-paired ring awaiting metadata, but no pre-shutter frame ring is captured.
- **Ultra HDR files are assembled by the core but not reader-verified.** Export format 3 writes an MPF Ultra HDR JPEG (SDR base + 4× gain map, 4-stop headroom, `hdrgm` XMP) from the linear master; structural MPF tests pass, but no external Ultra HDR reader or device display has validated the files yet. HEIF/AVIF pairing is not implemented.
- **Camera-color matrices are recorded, not yet the develop path.** Every RAW project stores a CCT-interpolated DNG color matrix + white-balance gains (`raw-camera-color.txt`, verified across frames), but rendered pixels still use LibRaw's color conversion.
- **Semantic proxy is a deterministic heuristic, not a neural model.** It is wired only into chroma noise reduction (skin ×0.25, foliage ×0.5); no LiteRT/CoreML model runs, and no other production path consumes it yet.
- **GPU ring remains undone.** NEON luma (sharpness) and bounded thread workers (large stack strips, deterministic) are implemented; there is no AHardwareBuffer/CVPixelBuffer ring or persistent-isolate bridge yet. Cancellation is an atomic token checked at strip/tile checkpoints (measured 16.2 ms on a synthetic registration stage on Termux — see TESTING). Performance claims below are measurements, not guarantees.
- **Measured on real Android hardware (Termux, synthetic 640×480 DNG bracket, 5 stages):** register ≈2.2–2.5 s, calibrate ≈2 ms, merge ≈45–59 ms, master ≈24–27 ms, preview ≈71–73 ms, peak RSS ≈184 MiB (`telemetry.json` per project). Full-resolution camera files will cost substantially more.
- **Known environment limits:** `core/tests/raw_project.py` hard-link assertions cannot pass where the Android sandbox denies hard links (the core correctly falls back to copies). The former `photo_parity.py` mesh-warp baseline failure was root-caused and fixed (mesh nodes are now residual flow; zero-displacement tiles no longer count as rejected coherent tiles).
- **iOS is unverified on hardware.** Swift changes are compile-shape-checked only; no iOS device, signing, or runtime validation has been performed.

## References

- [Termux OpenCV package](https://github.com/termux/termux-packages/tree/master/x11-packages/opencv)
- [OpenCV HDR tutorial](https://docs.opencv.org/4.12.0/d3/db7/tutorial_hdr_imaging.html)
- [OpenCV stitching API](https://docs.opencv.org/4.x/d1/d46/group__stitching.html)

### Live resource usage

Studio displays combined server and worker RAM (RSS), sampled peak RAM, CPU usage as a percentage of available logical cores, allocated project storage, scratch storage and free disk space. Readings refresh with project polling. Storage scans are cached for five seconds.

RSS can count shared pages twice. CPU and RAM readings exclude separate decoder processes, and the sampled peak may miss short-lived spikes. Android may restrict access to process or device memory statistics; inaccessible readings are shown as unavailable. No root or additional packages are required.

### Automatic projection recovery

For JPEG/PNG HDR stitching in Studio, Automatic first attempts spherical geometry. If the rotational camera solver rejects its estimate, Studio preserves that diagnostic and retries planar geometry using compatible completed-angle checkpoints. Explicit spherical or cylindrical settings remain strict. No source is discarded and memory, disk or encoding errors are not retried as geometry failures. A planar result may still fail if overlap or loop consistency is insufficient; inspect the report and source grouping.

### Live processing preview

Studio shows actual reduced-resolution image snapshots during analysis, exposure registration, HDR/stack merging, projection, panorama blending and applicable export operations. Registration previews compare the reference and current frame. Progressive blend previews show only completed canvas rows; black areas can be unfinished or outside image coverage. The preview uses approximate display tone mapping and is not a full-resolution export. Up to four snapshots per project are retained, with updates normally limited to one every two seconds. Preview failures do not interrupt the image renderer. New jobs clear the previous snapshots.

### Performance profiles

Select a profile in the Studio sidebar before starting a task. Adaptive (default) chooses up to 75% of affinity-visible CPU cores, bounded by available memory and readable CPU/SoC thermal zones. Battery saver uses up to two cores, Balanced half, High performance 75%, and Maximum all visible cores. These settings control thread budgets; actual CPU usage depends on the work.

Independent overlap comparisons and JPEG HDR radiance strips run concurrently when memory permits; disk-backed full-resolution frame alignment remains sequential. Parallel strip work preserves the motion halo and output ordering. Native numerical library thread pools are limited inside Studio workers to avoid oversubscription.

Adaptive checks memory and temperature at startup and before parallel stages. It does not monitor continuously inside native calls. Temperature readings may be unavailable. Processing code changes may invalidate existing angle checkpoints; originals remain unchanged.

### Camera focal length calibration

Open Render settings → Camera focal length. Choose automatic estimation, enter a 35 mm-equivalent focal length, enter physical focal length with the active sensor diagonal, or specify focal length in pixels at a known resolution.

To calibrate from photos, use a flat segment of known length. Keep the lens, zoom, focus and crop fixed, and capture at three or more well-separated depths. Import photos or capture browser camera frames and tap the segment endpoints. Enter absolute distances or relative axial displacements from the first position (0 mm).

HDRer fits focal length as a fraction of the image diagonal and estimates the distance-origin offset. It rejects inconsistent measurements. Save the profile per project. Spherical/cylindrical geometry uses the selected focal length as a locked parameter and still verifies rotational overlaps; planar geometry does not use it.

Optional phone motion assistance uses browser DeviceOrientation and DeviceMotion when permitted. Manually align the first view and set a reference; relative orientation drift, recent angular velocity and gravity-compensated acceleration provide guidance. Browser camera captures retain near-capture readings and warn about excessive motion. They do not correct geometry or measure depth. Imported photos have no synchronized sensor readings. Sensor and camera access require browser permission, may be unavailable, and stop when leaving calibration or hiding the page. All readings stay local. HDRer does not use a native sensor service. Browser camera frames can have a different lens, crop, stabilization and zoom than the external camera app; calibrate with the matching configuration. Neither the accelerometer nor gyro provides reliable metric depth, and this focal calibration is not a full intrinsic/distortion calibration.

### HDR fidelity controls

JPEG HDR uses coherent RGB exposure weights, a 0.4-stop disagreement threshold and reference-first motion fallback. Unrecoverable channels and pixels with no fully usable RGB observation are counted in the diagnostic report; clipped data is not fabricated. Studio no longer enables residual mesh/flow correction automatically for JPEG HDR: CLI users can explicitly opt in with --local-refine. The natural display curve is shared by the HDR result preview and SDR exports; it does not change the scene-linear master. Studio enables rectangular coverage cropping for HDR as well as SDR by default. Disable cropping to retain the irregular canvas. Cropping removes pixels outside the selected fully covered rectangle, not pixel resolution. These are conservative heuristics, not a guarantee of artifact-free results; source-camera processing, motion, parallax and calibration may still limit fidelity. Previously cached JPEG HDR angles are invalidated by the merge algorithm change.

### Free project storage or start again

Choose **Manage project storage** in Studio. **Clear cache and old renders** removes checkpoints, live snapshots, abandoned scratch directories and older render attempts; the current result and analysis remain. **Start over** removes all generated results, exports, analysis, reviewed groups and checkpoints, resets processing settings, and returns to Import with the existing imported photo copies, camera calibration and performance preference preserved. Download desired results first. Both actions require confirmation and are blocked while any project in the workspace is processing. The Flutter application manages workspace access locally. The released-byte count is estimated from allocated project-file storage, not a guarantee of immediately available filesystem space.

### Import mixed camera folders

Choose JPEG / PNG or Camera RAW before selecting files. The picker accepts mixed selections, including RAW+JPEG pairs. Studio filters filenames case-insensitively before uploading, displays imported and skipped counts, and never copies nonmatching files into the project. After the first import the project is locked to that format; use a separate project to process the other format. Older projects already containing mixed imports must be reimported into a fresh project. Source files on the device are never deleted by filtering.

### Diagnose image fidelity

In JPEG/PNG HDR render settings, select a **Diagnostic capture** angle (numbered according to Review angles). The selected angle is recomputed, even if cached. After processing ends, choose **Inspect processing stages**. Compare native-pixel PNG crops of the original reference, unregistered and registered exposures, calibrated HDR merge and an alternative inverse-sRGB merge. The alternative uses the same exposure times, registration and display exposure; its response is matched to the geometric mean of the calibrated midpoint. It does not change the HDR master. Panorama crops compare a fixed-exposure linear display (with SDR clipping), tone mapping and the final lossless PNG preview buffer. The response plot and downloadable manifest record all 256 calibrated and sRGB curve samples. Nine fixed regions, shared zoom and linked scrolling support detail inspection; angle, unregistered source and panorama coordinates are distinct. Diagnostics are capped at 128 MiB of PNG data per attempt, with a low-space guard and reserved allowance for merged/panorama stages. Large brackets may omit some crops. Existing render cleanup removes diagnostic data alongside its render. RAW, arbitrary ROI inspection and separate JPEG/TIFF export readback are not included. These comparisons locate artifacts; they do not establish the true camera response or automatically repair image quality.

### Step-by-step HDR processing

For JPEG/PNG HDR Merge or HDR Stitching, select **Start step-by-step HDR** in Render settings. This runs registration only. The manual stage list then enables the next dependency in order: camera response calibration, HDR angle merging, geometry solving, blending/cropping, HDR master encoding, and PNG preview/report generation. Each stage writes its outputs to the current render attempt and publishes a completion marker only after success. Failed or cancelled stages can be retried; completed stages are not rerun individually. The reviewed groups and settings are saved with the attempt; start a new render to change them. Select a diagnostic angle before starting to retain the stage comparison crops. Manual mode stores full-resolution aligned frames, merged angles and the blended canvas, so it needs more disk space than normal rendering. **Clear cache and old renders** frees finished manual intermediates while retaining the result; **Start over** removes unfinished attempts too and preserves imported photos. Resume between stages after restarting Studio. Ordinary Combine photos remains the automatic workflow. Manual mode is currently JPEG/PNG HDR only; analysis and export retain their existing independent actions.

Manual mode also lets you **Rerun** a saved stage. Confirm before deleting that stage and its downstream outputs (including affected exports and diagnostic crops); download previous results first. Original photos and earlier completed stages remain untouched. At **Merge HDR angles**, choose **Calibrated response** or **Standard inverse sRGB**. The latter is an explicit approximation for encoded images, normalized to the calibrated response midpoint, not a claim that the camera uses standard sRGB response. Calibration remains a prerequisite for both. Other render settings stay frozen. A preview-only rerun preserves the HDR master. Use storage cleanup when finished to remove saved intermediates.
