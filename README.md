# HDRer

Offline high-quality HDR merging and panorama stitching for Android/Termux.

## Automatic handheld rendering (experimental)

```sh
python hdrer.py auto /path/to/photos -o panorama.hdr --preview preview.png \
  --projection spherical --level --seam graphcut --local-refine --blend multiband \
  --checkpoint-dir ~/.cache/hdrer
python webui.py --port 8765
```

The default strict renderer uses compatible EXIF exposures and a shared calibrated response, conservative registration, planar graph geometry, motion-aware merging and tiled float compositing. For a wider rotational panorama, use `--projection cylindrical` or `--projection spherical`; optionally add `--level` for horizontal wave correction. A diagnostic JSON report accompanies the master. The web launcher uses this strict mode and prints the stable localhost address.

For missing or incompatible exposure metadata, explicitly opt into the separate approximate photometry prototype:

```sh
python hdrer.py auto /path/to/photos -o estimated.hdr --allow-estimated
```

This mode can estimate relative exposure from unsaturated aligned pixels with an assumed sRGB response. It is not guaranteed to recover true scene radiance from processed JPEGs. Review its separate diagnostic report, rejected frames and coverage. This path is experimental and does not yet share all strict-mode safeguards or preview options.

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

## HDRer Studio

Run `python webui.py` and open `http://127.0.0.1:8765/`. Create a project, select photos from the Android browser file picker, and analyze. JPEG/PNG projects display editable angle groups and exposure metadata; review edits are checked against the current source hashes before rendering. RAW projects show thumbnails and launch the native automatic RAW engine; RAW groups are not editable yet. Do not mix RAW and JPEG/PNG within one project.

Choose a processing mode and Best quality or Fast. The automatic projection option defaults to planar for ordinary stitching and spherical for HDR stitching; single-angle jobs require no projection. Explicit projection and crop controls remain available. Render, analysis and export tasks show estimated overall progress, measured frame/row/view counters, current operation, elapsed time, stage-only ETA when measurable, recent stage history and a copyable technical log. Native operations without a measurable counter display an indeterminate stage bar and time since the last report. Overall progress uses workflow stage weights, not predicted runtime; 100% is set only after the process exits successfully. Cancel and retry to reuse cached completed JPEG angles. Projects, imported copies and results persist under the workspace. Final panorama composition restarts on retry; RAW jobs restart entirely.

Inspect the tone-mapped panorama with zoom, adjust SDR exposure, and create PNG, TIFF, JPEG, Radiance HDR or codec-dependent OpenEXR exports. Download the diagnostic report. Imported photos are copied into the local workspace; monitor disk space. The preview is SDR, not a native HDR-display or immersive 360 viewer. Native Android browser/device validation is deferred.

## Automatic handheld alignment

Every HDR bracket and stack uses exposure-normalized feature matching, selects a similarity, affine or perspective transform, retries with AKAZE (or ORB when AKAZE is unavailable) when SIFT fails, and tries independently verified phase correlation as a translation fallback. Small residual transforms are refined with ECC only when independent spatial agreement improves. If the preferred sharp reference cannot align all frames, the engine tries up to two alternate references and a verified intermediary path. Invalid warp borders are masked. Low-feature same-angle grouping also tries phase correlation on projects of up to 24 images to bound mobile processing cost. Planar stitching uses exposure-normalized mutual features; rotational stitching retains global camera optimization.

The Best quality Studio preset enables a confidence-gated residual mesh for noise-reduction stacks and JPEG HDR brackets, with guarded dense optical flow as a fallback and high-precision payload refinement in RAW HDR and RAW noise-reduction jobs. The mesh estimates overlapping local translations, rejects isolated or incoherent controls, limits strain, interpolates supported displacements, and accepts the result only when proxy correlation improves without significant coverage loss. Unsupported controls stay at global alignment. The two residual methods are alternatives, not successive resamplings. Moving-object removal deliberately retains global geometry rather than warping transient subjects into agreement. Failed registrations are reported, never silently accepted; strict jobs require reliable frames unless partial results are explicitly permitted. Strong depth discontinuities, large parallax, major viewpoint changes, blur and absent texture remain physical constraints. This is residual stack alignment, not a full scene-depth or inter-angle panorama mesh optimizer. Native Android and real-photo validation remain pending.

## Adaptive mobile resource management

The Studio output limit defaults to Automatic (0 in advanced settings; a 200 MP canvas safety ceiling). An explicit limit constrains the final canvas, not the sum of input megapixels. Existing projects retain their selected limit; set it to 0 for automatic. Original images are never reduced to fit the budget.

JPEG HDR, RAW HDR and Stack Merge decode one source at a time, store full-resolution source/aligned arrays on disk, and use adaptive strip buffers for global and local warping and radiance or temporal merging. Alignment proxies retain their existing reduced resolution; the native master remains full resolution. Available memory and cgroup limits determine the working-buffer target; the compositor chooses 128/256/512-pixel tiles. Temporary data live beside the render output and are removed after successful/failed processing via temporary-directory cleanup (an abrupt OS kill may leave scratch files). Each angle reports memory target and temporary array storage. Explicit free-space guards fail before many large allocations.

This is not a hard RAM ceiling: a single image decode, OpenCV's native routines, panorama seam/projection preparation, checkpoint reads and final image encoding can still need substantial memory. Real Android peak memory and throughput require device testing. Keep sufficient free local storage and do not delete the original inputs.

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

See [automatic workflow and quality requirements](docs/automatic-workflow.md).

The first grouping prototype can be run with:

```sh
python analyze.py ~/storage/shared/DCIM/YourPhotos -o groups.json
```

It reports candidate groups and pair diagnostics using exposure-normalized feature matching and conservative geometry constraints. It reads EXIF using ExifTool when installed, reports nominal exposure differences, and identifies exact duplicate files. The strict and estimated automatic render commands consume these candidate groups; grouping alone does not infer missing exposure ratios. Thresholds require real-data calibration.

## Status

Experimental. Native Termux is the primary target; desktop Linux is a secondary target. No root, cloud, or graphical display is required. Do not treat the initial planar HDR panorama implementation as production-quality or as a full spherical stitcher.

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
2. Register brackets: exposure-robust MTB plus subpixel refinement, valid masks, local motion detection and deghosting.
3. Reconstruct scene radiance: calibrated response (Debevec/Robertson) for encoded inputs; noise/saturation-aware linear merge for RAW. Use a shared response across compatible bracket groups. Exposure fusion (Mertens) is an optional SDR mode, never labeled as true HDR.
4. Solve panorama geometry using mid-exposure proxies: SIFT, robust matching, global bundle adjustment, lens distortion and spherical/cylindrical projections. Reuse the same geometry for linear HDR data and masks. Initial planar homography chaining is deliberately limited.
5. Composite: float32 radiance through warping and blending, robust overlap gains, seam optimization and float multiband blending; never feed HDR radiance through the standard integer panorama blender. Preserve valid masks, scene-relative scale and highlight values above 1.0.
6. Output: float EXR/RGBE HDR, global natural tone mapping to 16-bit TIFF/PNG or JPEG; optional GPano and Ultra HDR JPEG gain maps later.
7. Resource control: proxy-resolution geometry, tile/stream full-resolution rendering, bounded memory and threads, resumable jobs, explicit progress and failure diagnostics. No silent downscaling or overwrites.

## Roadmap

See [the professional quality roadmap](docs/roadmap.md) for P0–P8 deliverables, acceptance gates, and current implementation status.

## References

- [Termux OpenCV package](https://github.com/termux/termux-packages/tree/master/x11-packages/opencv)
- [OpenCV HDR tutorial](https://docs.opencv.org/4.12.0/d3/db7/tutorial_hdr_imaging.html)
- [OpenCV stitching API](https://docs.opencv.org/4.x/d1/d46/group__stitching.html)

### Live resource usage

The Studio workspace displays current combined server/worker resident memory (RSS), sampled peak RSS, CPU utilization normalized to available logical cores, allocated project file storage, temporary scratch files and free space on the project filesystem. The values refresh with project polling; the directory scan is cached for five seconds. Summed RSS may count shared pages twice; CPU/RAM do not include independent decoder subprocesses, and the peak is sampled rather than a kernel high-water mark. Android may restrict access to process or device memory statistics; inaccessible readings are shown as unavailable. No root or additional packages are required.

### Automatic projection recovery

For JPEG/PNG HDR stitching in Studio, Automatic first attempts spherical geometry. If the rotational camera solver rejects its estimate, Studio preserves that diagnostic and retries planar geometry using compatible completed-angle checkpoints. Explicit spherical or cylindrical settings remain strict. No source is discarded and memory, disk or encoding errors are not retried as geometry failures. A planar result may still fail if overlap or loop consistency is insufficient; inspect the report and source grouping.

### Live processing preview

Studio shows actual reduced-resolution image snapshots during analysis, exposure registration, HDR/stack merging, projection, panorama blending and applicable export operations. Registration previews compare the reference and current frame. Progressive blend previews show only completed canvas rows; black areas can be unfinished or outside image coverage. The preview uses approximate display tone mapping and is not a full-resolution export. Up to four snapshots per project are retained, with updates normally limited to one every two seconds. Preview failures do not interrupt the image renderer. New jobs clear the previous snapshots.

### Performance profiles

Select a profile in the Studio sidebar before starting a task. Adaptive (default) chooses up to 75% of affinity-visible CPU cores, bounded by available memory and readable CPU/SoC thermal zones. Battery saver uses up to two cores, Balanced half, High performance 75%, and Maximum all visible cores. These are thread budgets, not guaranteed CPU utilization. Independent overlap comparisons and JPEG HDR radiance strips run concurrently when memory permits; disk-backed full-resolution frame alignment remains sequential. Parallel strip work preserves the motion halo and output ordering. Native numerical library thread pools are limited inside Studio workers to avoid oversubscription. Adaptive checks thermal/memory data at startup and when scheduling the parallel stages, not continuously during individual native calls. Missing temperature data is not guessed. The new processing code may invalidate previous angle checkpoints; originals are unchanged.

### Camera focal length calibration

In Render settings → Camera focal length, select automatic estimation, manual 35mm-equivalent millimeters, physical millimeters with the active sensor diagonal, or pixels at a known image resolution. For target calibration, use a flat measured segment, fixed lens/zoom/focus/crop, and three or more substantially separated depths. Import photos or capture browser camera frames and tap the segment endpoints. Enter absolute distances or relative axial displacements from the first position (0 mm). The fit estimates focal length normalized to image diagonal and a distance-origin offset, and rejects inconsistent measurements. Save the profile per project. Spherical/cylindrical geometry uses the selected focal length as a locked parameter and still verifies rotational overlaps; planar geometry does not use it.

Optional phone motion assistance uses browser DeviceOrientation and DeviceMotion when permitted. Manually align the first view and set a reference; relative orientation drift, recent angular velocity and gravity-compensated acceleration provide guidance. Browser camera captures retain near-capture readings and report excessive motion as a warning, not a fabricated correction or depth measurement. Imported photos have no synchronized sensor readings. Sensor and camera access require browser permission, may be unavailable, and stop when leaving calibration or hiding the page. No cloud upload or native sensor service is used. Browser camera frames can have a different lens, crop, stabilization and zoom than the external camera app; calibrate with the matching configuration. Neither the accelerometer nor gyro provides reliable metric depth, and this focal calibration is not a full intrinsic/distortion calibration.
