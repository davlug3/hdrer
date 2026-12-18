# HDRer workflow and technical reference

Detailed reference for the Flutter app and Python Studio; some sections describe experimental or legacy workflows. See the root README for current build instructions.

Merge exposure brackets into HDR images, stitch panoramas and combine repeated photos on Android/Termux. All processing runs locally.

## Automatic handheld rendering (experimental)

```sh
python hdrer.py auto /path/to/photos -o panorama.hdr --preview preview.png \
  --projection spherical --level --seam graphcut --local-refine --blend multiband \
  --checkpoint-dir ~/.cache/hdrer
python webui.py --port 8765
```

The strict renderer requires compatible EXIF exposures. It aligns photos, solves planar graph geometry or rotational geometry, calibrates a shared camera response, merges exposures while accounting for motion, and blends floating-point HDR data in tiles. For a wider rotational panorama, use `--projection cylindrical` or `--projection spherical`; optionally add `--level` for horizontal wave correction. The renderer writes a diagnostic JSON report alongside the master. The web launcher uses strict mode and prints its localhost address.

For missing or incompatible exposure metadata, explicitly opt into the separate approximate photometry prototype:

```sh
python hdrer.py auto /path/to/photos -o estimated.hdr --allow-estimated
```

This mode estimates relative exposure from unsaturated, aligned pixels using an assumed sRGB response. Processed JPEGs may not contain enough information to recover true scene radiance. Review its separate diagnostic report, rejected frames and coverage. This path is experimental and does not yet share all strict-mode safeguards or preview options.

The strict engine also supports rotational bundle adjustment and partial spherical/cylindrical projection. The estimated-photometry engine remains planar. Guarded residual optical flow and graph-cut seam selection are opt-in. They can fall back to global alignment or feather blending with diagnostics. Neither engine guarantees full 360 seam closure or strong parallax correction. On-device tests are deferred by request; desktop CI does not establish Termux compatibility.

## Photo workflows

- **Automatic:** suggests a mode from viewing-angle groups and exposure metadata; ambiguous cases require a manual choice.
- **Photo Stitching:** ordinary overlapping JPEG/PNG photos, including small mosaics and vertical captures. No exposure metadata required. Auto projection defaults to planar and optional rectangular crop uses only covered pixels. Exports SDR 16-bit PNG/TIFF or JPEG.
- **HDR Merge:** multiple different exposures of one reviewed angle.
- **HDR Stitching:** multiple viewing angles with brackets.
- **Stack Merge:** repeated similar-exposure JPEG/PNG or RAW photos of one or more viewing angles. Choose Automatic (observed majority consensus), Noise Reduction (reference-preserving temporal average), Remove People / Moving Objects (majority background consensus), or Clean Plate (at least two-thirds agreement). Singleton angles are retained and reported. All modes align handheld frames geometrically and use valid coverage masks. Best-quality noise reduction also uses guarded local optical flow, including on developed linear RAW data; consensus modes deliberately avoid local flow that might erase motion evidence. For multiple angles, merge each angle before float stitching.

```sh
python stitch_auto.py /path/to/photos -o stitched.png --preview preview.png --report report.json
python stack_auto.py /path/to/repeated-shots --purpose remove_people -o clean.png --preview clean-preview.png --report clean-report.json
python stack_auto.py /path/to/raw-stacks --input-type raw -o clean-raw.png --preview raw-preview.png --report raw-report.json
```

These commands produce display-referred SDR, not reconstructed HDR. For people removal, take at least three shots (preferably five or more) from the same position, with the background visible in a majority of frames at each location. The algorithm merges actual agreeing observations, not generated content; if evidence is insufficient, the reference remains. Persistent foreground may remain or be mistaken for background, and strong parallax may prevent reliable registration. In the Studio choose Stack Merge explicitly for RAW (RAW Automatic retains its HDR path). RAW requires compatible exposure metadata and LibRaw. For multiple angles choose planar, cylindrical or spherical projection. Existing denoise API/CLI defaults remain noise reduction for compatibility. Exposure bracketing within an angle requires HDR. RAW group editing, real-camera tests, calibrated sensor noise models and cross-angle exposure compensation remain pending. The projection selector is independent of image dimensions.

## Flutter Studio image quality

New mobile renders use a higher-resolution seam proxy, guarded multiband blending and spatial RAW motion rejection. A local residual mesh only activates when overlap patches have sufficient texture, unique correlation peaks, measurable improvement and consistent neighboring controls. This is a bounded image-space correction for small local misalignments, including some parallax and row-dependent shifts. Conflicting displacement layers are not averaged, and a row-dependent residual fit is accepted only if held-out controls improve. It is not metric depth reconstruction, camera translation estimation or calibrated rolling-shutter compensation. Large parallax, moving subjects, extreme lens distortion and 360-degree closure still require special care; residual meshes are disabled for closed 360-degree canvases.

Automatic rotational calibration evaluates a shared first-order radial coefficient on held-out feature matches. It retains the original model unless the evidence is strong and the corrected geometry passes validation. Explicit lens profiles take precedence. Optional horizon leveling assumes consistent camera up directions; it does not measure gravity or identify a real horizon. Optional overlap matching estimates small, robust per-channel relative gains from overlapping linear radiance with the first view anchored. It changes relative radiance and is off by default.

RAW view/edit screens develop the full sensor image into an inspection PNG using LibRaw, with camera white balance and display gamma. The preview is approximate and may take considerable memory. It does not replace the linear RAW merge and never overwrites the source.

The Export screen provides uncompressed 32-bit float OpenEXR with linear RGB and coverage alpha, and uncompressed 16-bit display RGB TIFF with coverage alpha. TIFF uses global tone mapping for HDR, or an sRGB transfer with explicit SDR clamping for direct/stack jobs. Crop selects the largest completely covered rectangle for these exports only. Uncropped masters and original radiance are preserved. Large uncompressed exports need substantial free storage.

Quality settings and diagnostics persist in each native render; registration and calibration may be reused across variants. Real-image quality benchmarks, physical-device profiling, depth-aware geometry and sensor-timed rolling-shutter compensation remain pending.

## Flutter Studio workspaces

Import copies originals into an app-owned workspace. Open it from Projects after a restart to continue editing. A legacy native render can still be opened for export or resume. It has no editable import manifest. Delete removes the selected workspace, including its local copies and render history. Export the files you want to keep first.

- Analyze compares up to 24 originals using aligned image proxies and exposure metadata. Supported RAW files require LibRaw and recorded shutter, aperture and ISO. Review ambiguous matches and duplicates in Organize.
- In Stitch, **Single photos** accepts 2–16 overlapping JPEG/PNG or matching-exposure RAW views. Excluded photos are skipped. Use normal orientation for JPEG/PNG. This mode writes a 16-bit sRGB PNG and reports gamut clipping. Use brackets for a scene-linear Radiance HDR master.
- Completed renders can be reused. Retries resume from the last committed stage. Lens and edit changes can reuse compatible registration and calibration. RAW SDR stack edits require new registration. Each variant may consume substantial disk space. Cache storage lives until the workspace is deleted.
- Expand processing diagnostics to inspect available alignment inliers, motion rejection, saturation, coverage and loop error. Rejection counts measure disagreement and cannot certify a ghost-free frame. Real-camera and physical-device validation remain pending.

## HDRer Studio

Run `python webui.py` and open `http://127.0.0.1:8765/` for the web studio, or use the Flutter studio in `app/` organized into five windows (**Projects**, **Import**, **HDR Merge**, **Stitch**, **Export**) with an **Organize** modal, per-photo pre-process editing, and **Pro Camera** RAW capture. JPEG/PNG projects display editable angle groups and exposure metadata; review edits are checked against the current source hashes before rendering. RAW projects show thumbnails and launch the native automatic RAW engine; RAW groups are not editable yet. Do not mix RAW and JPEG/PNG within one project.

Choose a processing mode and quality preset. Automatic projection selects planar for ordinary stitching and spherical for HDR stitching. Single-angle jobs need no projection. You can choose projection and crop settings manually.

Render, analysis and export tasks show estimated overall progress, measured frame/row/view counters, current operation, elapsed time, stage-only ETA when measurable, recent stage history and a copyable technical log. Native operations without a measurable counter display an indeterminate stage bar and time since the last report. The overall percentage is weighted by processing stages and does not predict remaining runtime. Studio reports 100% only after the worker exits successfully.

Cancel and retry to reuse cached completed JPEG angles. Projects, imported copies and results persist under the workspace. Final panorama composition restarts on retry; RAW jobs restart entirely.

Inspect the tone-mapped panorama with zoom, adjust SDR exposure, and create PNG, TIFF, JPEG, Radiance HDR or codec-dependent OpenEXR exports. Download the diagnostic report. Imported photos are copied into the local workspace; monitor disk space. The preview is SDR, not a native HDR-display or immersive 360 viewer. Native Android browser/device validation is deferred.

## Automatic handheld alignment

Every HDR bracket and stack uses exposure-normalized feature matching, selects a similarity, affine or perspective transform, retries with AKAZE (or ORB when AKAZE is unavailable) when SIFT fails, and tries independently verified phase correlation as a translation fallback. Small residual transforms are refined with ECC only when independent spatial agreement improves. If the preferred sharp reference cannot align all frames, the engine tries up to two alternate references and a verified intermediary path. The engine masks invalid warp borders.

Low-feature same-angle grouping also tries phase correlation on projects of up to 24 images to bound mobile processing cost. Planar stitching uses exposure-normalized mutual features; rotational stitching retains global camera optimization.

The Best quality Studio preset enables a confidence-gated residual mesh for noise-reduction stacks and JPEG HDR brackets, with guarded dense optical flow as a fallback and high-precision payload refinement in RAW HDR and RAW noise-reduction jobs. The mesh estimates overlapping local translations, rejects isolated or incoherent controls, limits strain, interpolates supported displacements, and accepts the result only when proxy correlation improves without significant coverage loss. Unsupported controls stay at global alignment. The engine uses one residual method per refinement, avoiding successive resampling.

Moving-object removal deliberately retains global geometry rather than warping transient subjects into agreement. Failed registrations are reported, never silently accepted; strict jobs require reliable frames unless partial results are explicitly permitted. Strong depth discontinuities, large parallax, major viewpoint changes, blur and absent texture remain physical constraints. This is residual stack alignment, not a full scene-depth or inter-angle panorama mesh optimizer. Native Android and real-photo validation remain pending.

## Adaptive mobile resource management

The Studio output limit defaults to Automatic (0 in advanced settings; a 200 MP canvas safety ceiling). An explicit limit constrains the final canvas, not the sum of input megapixels. Existing projects retain their selected limit; set it to 0 for automatic. Original images are never reduced to fit the budget.

JPEG HDR, RAW HDR and Stack Merge decode one source at a time, store full-resolution source/aligned arrays on disk, and use adaptive strip buffers for global and local warping and radiance or temporal merging. Alignment proxies retain their existing reduced resolution; the native master remains full resolution. Available memory and cgroup limits determine the working-buffer target; the compositor chooses 128/256/512-pixel tiles. Temporary data live beside the render output and are removed after successful/failed processing via temporary-directory cleanup (an abrupt OS kill may leave scratch files). Each angle reports memory target and temporary array storage. Explicit free-space guards fail before many large allocations.

Peak RAM can exceed the working-buffer target during image decoding, native OpenCV operations, seam and projection preparation, checkpoint reads and final encoding. Real Android peak memory and throughput require device testing. Keep sufficient free local storage and do not delete the original inputs.

## Advanced quality options

- `--blend multiband --bands 4`: masked float Laplacian pyramid blending; tile sizes must be multiples of the pyramid scale.
- `--checkpoint-dir ~/.cache/hdrer`: reuse completed angle merges after an interruption or rerender with different panorama settings. Use a new output/report path if files already exist; final composition restarts.
- `--lens-profile /path/to/calibration.json`: explicit calibrated correction after bracket merging, before panorama geometry. Requires matching Make, Model and native image size/orientation. Do not invent profile coefficients. JSON fields: Make, Model, size [width,height], K (3×3 intrinsics), distortion [k1,k2,p1,p2,k3], optional LensModel and FocalLength, ca_radial_bgr (three coefficients), vignette_gain (two coefficients). No automatic calibration or correction of distortion before bracket registration yet.

## RAW automatic rendering (experimental)

```sh
pkg install clang pkg-config libraw
sh native/build.sh
python raw_auto.py /path/to/raw-photos -o panorama.hdr --projection spherical
```

The native LibRaw decoder develops linear 16-bit images using fixed settings and no automatic brightness or synthetic highlight recovery. The RAW-only pipeline groups angle proxies, warps the linear data, merges with fixed-camera shutter ratios, and renders a float HDR panorama. Do not mix RAW/JPEG in the same RAW job; mixed ISO/aperture and missing RAW exposure metadata are not yet supported. Camera format coverage depends on LibRaw. Actual camera RAW samples and Termux installation remain unverified.

## Primary workflow

Capture in any camera app, with handheld auto bracketing or manual exposure variation. Import the unordered source folder. HDRer will group similar angles, align and deghost each group, merge scene-linear HDR per angle, then solve and blend the panorama globally. No fixed bracket count or tripod required by the target workflow.

See [automatic workflow and quality requirements](automatic-workflow.md).

The first grouping prototype can be run with:

```sh
python analyze.py ~/storage/shared/DCIM/YourPhotos -o groups.json
```

It reports candidate groups and pair diagnostics using exposure-normalized feature matching and conservative geometry constraints. It reads EXIF using ExifTool when installed, reports nominal exposure differences, and identifies exact duplicate files. The strict and estimated automatic render commands consume these candidate groups; grouping alone does not infer missing exposure ratios. Thresholds require real-data calibration.

## Status

HDRer is experimental. Flutter Android/iOS is the mobile app; the Python CLI and local web Studio remain available for Termux and desktop Linux. No root, cloud, or graphical display is required. Do not treat the initial planar HDR panorama implementation as production-quality or as a full spherical stitcher.

## Installation (Termux)

For a fresh checkout:

```sh
pkg install git
git clone https://github.com/davlug3/hdrer.git
cd hdrer
sh setup.sh --storage --start
```

For an existing checkout or the missing `libdbus-1.so` error:

```sh
cd ~/hdrer
git pull --ff-only
sh setup.sh --repair --start
```

The bootstrap uses the official Termux apt packages and explicitly installs D-Bus (required by Qt6/OpenCV). It checks OpenCV imports, required registration functions, JPEG/PNG/HDR codecs and HDRer worker imports. If a normal install fails the runtime probe, it retries with a targeted package repair. It never installs desktop Python wheels or manually creates shared-library symlinks.

Optional switches: `--raw` installs LibRaw and compiles/checks the native decoder; `--storage` requests shared-storage access; `--upgrade` explicitly opts into a Termux package upgrade; `--check` only verifies dependencies. For mismatched Termux package versions, try `sh setup.sh --upgrade --repair`. Failed probes print package and shared-library diagnostics.

To optionally use a project-local Python virtual environment:

```sh
sh setup.sh --venv --start
```

The environment is created with `--system-site-packages --without-pip` so it uses native Termux OpenCV and NumPy without installing desktop wheels. Subsequent setup checks and `start.sh` automatically use `.venv/bin/python` when a compatible `.venv` exists. Studio workers inherit the same interpreter. No activation is required. After a major Python package upgrade, recreate the environment if it no longer imports native dependencies; rename the old `.venv` before running `sh setup.sh --venv`.

For subsequent launches:

```sh
sh start.sh
# Or choose another port:
sh start.sh --port 8766
```

Open `http://127.0.0.1:8765/` (or the configured port). The home page issues a per-server HttpOnly SameSite session cookie; API access requires that cookie. After a server restart, reload the home page. Studio is bound to loopback and rejects foreign Host/Origin and cross-site requests. It is intended for a trusted local device, not public hosting. Keep Termux running during rendering. The setup and launcher set the Termux library search path for their own process tree, and Studio explicitly passes it to processing workers. Restart any previously running server after upgrading. For manual troubleshooting, use `LD_LIBRARY_PATH="$PREFIX/lib" python webui.py`. Native Android installation is still awaiting device verification; desktop CI checks script logic, not Android package availability.

## Commands (initial baseline)

```sh
python hdrer.py merge --times 0.002 0.016 0.125 -o merged.hdr -- dark.jpg middle.jpg bright.jpg
python hdrer.py stitch -o panorama.jpg left.jpg center.jpg right.jpg
python hdrer.py hdr-panorama project.json -o panorama.hdr
```

Merge and HDR panorama accept 8-bit JPEG/PNG inputs with manually supplied positive shutter times in seconds, fixed ISO/aperture/white balance, and identical dimensions within each bracket. Shoot with locked focus and exposure settings across panorama positions. HDR panorama currently requires adjacent ordered views with substantial overlap, modest field of view, and accurately aligned static brackets. This manual command is retained as a baseline; use the automatic commands above for unordered photo groups. Outputs .hdr or .exr (EXR depends on the OpenCV build). HDRer uses its own streaming Radiance RGBE reader and writer, independent of optional OpenCV HDR codecs. RGBE preserves scene-relative high dynamic range with shared-exponent quantization, not lossless float precision. Radiance files contain linear radiance; an ordinary Android gallery may not display them correctly.

Project JSON example:

```json
{"views":[{"images":["left-dark.jpg","left-mid.jpg","left-bright.jpg"],"times":[0.002,0.016,0.125]},{"images":["right-dark.jpg","right-mid.jpg","right-bright.jpg"],"times":[0.002,0.016,0.125]}]}
```

Paths are relative to the manifest. Use identical bracket schedules across views for the first prototype. Keep originals; outputs must not already exist.

## Architecture and quality requirements

1. Ingest: validate files, extract EXIF exposure/ISO/aperture/orientation, explicit override, deterministic bracket grouping, LibRaw linear RAW development, ICC handling.
2. Register brackets: exposure-tolerant MTB plus subpixel refinement, valid masks, local motion detection and deghosting.
3. Reconstruct scene radiance: calibrated response (Debevec/Robertson) for encoded inputs; noise/saturation-aware linear merge for RAW. Use a shared response across compatible bracket groups. Exposure fusion (Mertens) is an optional SDR mode, never labeled as true HDR.
4. Solve panorama geometry using mid-exposure proxies: SIFT, outlier-resistant matching, global bundle adjustment, lens distortion and spherical/cylindrical projections. Reuse the same geometry for linear HDR data and masks. Initial planar homography chaining is deliberately limited.
5. Composite: float32 radiance through warping and blending, outlier-resistant overlap gains, seam optimization and float multiband blending; never feed HDR radiance through the standard integer panorama blender. Preserve valid masks, scene-relative scale and highlight values above 1.0.
6. Output: float EXR/RGBE HDR, global natural tone mapping to 16-bit TIFF/PNG or JPEG; optional GPano and Ultra HDR JPEG gain maps later.
7. Resource control: proxy-resolution geometry, tile/stream full-resolution rendering, bounded memory and threads, resumable jobs, explicit progress and failure diagnostics. No silent downscaling or overwrites.

## Roadmap

See [the professional quality roadmap](roadmap.md) for P0–P8 deliverables, acceptance gates, and current implementation status.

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

Choose **Manage project storage** in Studio. **Clear cache and old renders** removes checkpoints, live snapshots, abandoned scratch directories and older render attempts; the current result and analysis remain. **Start over** removes all generated results, exports, analysis, reviewed groups and checkpoints, resets processing settings, and returns to Import with the existing imported photo copies, camera calibration and performance preference preserved. Download desired results first. Both actions require confirmation and are blocked while any project in the workspace is processing. A workspace lock prevents multiple updated Studio servers from accessing the same workspace concurrently; stop old servers before upgrading, or use a separate --workspace directory. The released-byte count is estimated from allocated project-file storage, not a guarantee of immediately available filesystem space.

### Import mixed camera folders

Choose JPEG / PNG or Camera RAW before selecting files. The picker accepts mixed selections, including RAW+JPEG pairs. Studio filters filenames case-insensitively before uploading, displays imported and skipped counts, and never copies nonmatching files into the project. After the first import the project is locked to that format; use a separate project to process the other format. Older projects already containing mixed imports must be reimported into a fresh project. Source files on the device are never deleted by filtering.

### Diagnose image fidelity

In JPEG/PNG HDR render settings, select a **Diagnostic capture** angle (numbered according to Review angles). The selected angle is recomputed, even if cached. After processing ends, choose **Inspect processing stages**. Compare native-pixel PNG crops of the original reference, unregistered and registered exposures, calibrated HDR merge and an alternative inverse-sRGB merge. The alternative uses the same exposure times, registration and display exposure; its response is matched to the geometric mean of the calibrated midpoint. It does not change the HDR master. Panorama crops compare a fixed-exposure linear display (with SDR clipping), tone mapping and the final lossless PNG preview buffer. The response plot and downloadable manifest record all 256 calibrated and sRGB curve samples. Nine fixed regions, shared zoom and linked scrolling support detail inspection; angle, unregistered source and panorama coordinates are distinct. Diagnostics are capped at 128 MiB of PNG data per attempt, with a low-space guard and reserved allowance for merged/panorama stages. Large brackets may omit some crops. Existing render cleanup removes diagnostic data alongside its render. RAW, arbitrary ROI inspection and separate JPEG/TIFF export readback are not included. These comparisons locate artifacts; they do not establish the true camera response or automatically repair image quality.

### Step-by-step HDR processing

For JPEG/PNG HDR Merge or HDR Stitching, select **Start step-by-step HDR** in Render settings. This runs registration only. The manual stage list then enables the next dependency in order: camera response calibration, HDR angle merging, geometry solving, blending/cropping, HDR master encoding, and PNG preview/report generation. Each stage writes its outputs to the current render attempt and publishes a completion marker only after success. Failed or cancelled stages can be retried; completed stages are not rerun individually. The reviewed groups and settings are saved with the attempt; start a new render to change them. Select a diagnostic angle before starting to retain the stage comparison crops. Manual mode stores full-resolution aligned frames, merged angles and the blended canvas, so it needs more disk space than normal rendering. **Clear cache and old renders** frees finished manual intermediates while retaining the result; **Start over** removes unfinished attempts too and preserves imported photos. Resume between stages after restarting Studio. Ordinary Combine photos remains the automatic workflow. Manual mode is currently JPEG/PNG HDR only; analysis and export retain their existing independent actions.

Manual mode also lets you **Rerun** a saved stage. Confirm before deleting that stage and its downstream outputs (including affected exports and diagnostic crops); download previous results first. Original photos and earlier completed stages remain untouched. At **Merge HDR angles**, choose **Calibrated response** or **Standard inverse sRGB**. The latter is an explicit approximation for encoded images, normalized to the calibrated response midpoint, not a claim that the camera uses standard sRGB response. Calibration remains a prerequisite for both. Other render settings stay frozen. A preview-only rerun preserves the HDR master. Use storage cleanup when finished to remove saved intermediates.

### Display color and viewing (Phase 4)

The working merge buffer remains scene-linear float32 in sRGB/Rec.709 primaries.
Viewer adjustments are separate temporary sRGB SDR proofs. TIFF exports support
selectable primaries and transfer, RGB matrix/TRC ICC profiles and encoded-domain
3D .cube LUTs; EXR exports use selected linear primaries and retain signed float
values and coverage. HLG/PQ exports are experimental signals, not a calibrated
HDR display/mastering workflow. Durand-style local mapping uses a coarse
range-weighted base/detail approximation. Camera/input ICC and CLUT profiles,
native HDR/wide-gamut display, complete EXIF tag coverage, large-image tiled display
and real-device validation remain outstanding.

### Handheld motion limits

[Consensus deghost](handheld-brackets.md) can suppress transient objects when the background has stronger support. Persistent subjects may remain. Repetitive patterns can leave local alignment dependent on the global transform. Real handheld and device performance checks for these changes remain pending.

## Native GPU stacking (2026-12-18)

GPU work resumed for Median, Lighten and Darken through `hdrer_stack_rows`. Android uses Vulkan with NDK glslc and iOS uses Metal. Eligible strips have 3–16 inputs and at least 8,192 pixels. Each backend reuses one buffer of about 9 MiB and checks a small result against CPU before enabling each mode. The kernel orders nonnegative float bit patterns and returns observed endpoints. CPU code averages the median pair in double precision. Unsupported inputs, contention and dispatch failures use the full-resolution CPU implementation.

Static encoded-image HDR radiance and motion classification now have GPU-assisted paths with CPU fallback. The fused motion kernel also calculates weighted radiance, but production motion-aware reconstruction and consensus still use CPU. RAW-specific merge loops, alignment and panorama blending remain on CPU. Physical-device execution and speed gains remain unverified.
