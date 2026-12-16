# HDRer computational photography studio

Offline, full-resolution, shared native core, with Python/Termux retained as reference.
Status labels: implemented primitive, integrated, validated on device. Never conflate them.

**First-class quality requirement:** [imperfect handheld exposure brackets](handheld-brackets.md). Global alignment alone is not sufficient for local parallax or independently moving subjects.

| Wave | Deliverables | Acceptance gate |
| --- | --- | --- |
| 1 | Native stack averaging, majority/clean plate; automatic grouping, RAW, registration parity | numerical parity, invalid masks, motion, real brackets |
| 2 | Spherical/cylindrical, multi-row, loop closure, seam/multiband, lens/parallax correction | synthetic geometry, real 360 captures, coverage and seam metrics |
| 3 | Camera2/AVFoundation capture, manual exposure/focus, AEB, RAW, gyro guidance | device-specific capability detection and real captures |
| 4 | Non-destructive edit recipe, exposure/WB/curves, crop, masks, history | immutable linear master, deterministic preview/export |
| 5 | HDR display, 360 viewer, ICC/Ultra HDR/GPano, HEIF and metadata | codec and display round trips |
| 6 | Resource budgets, stage recovery, background jobs, GPU where verified | memory/thermal/device benchmarks |
| 7 | Automated releases, personal signing, regression UI and real-image validation | install and upgrade tests, no permanent iOS signing promise |

Current increment: dependency-free native stack row primitive (average, observed majority, clean plate); not wired into project workflow or native UI. It uses aligned equal-exposure linear input, an absolute tolerance in the supplied scale, and conservative reference fallback. It is not yet numerical parity with Python's reference-preserving denoiser or consensus implementation. Next integrate disk-backed project storage, alignment, scale-aware thresholds and parity fixtures before enabling native stack mode.

Preserve originals, validity masks, shared scene-linear scale and explicit failure diagnostics. No generated missing detail. All processing remains local. See roadmap.md for Python reference state.

Native stack project integration: HDRER3 manifest, strict equal-exposure metadata, existing registration and stage recovery, bounded strip conversion, 16-bit sRGB SDR master and thumbnail. Mobile creation/export UI is not yet wired. Fixed tolerance and simple averaging remain experimental; Python parity and real-device validation pending.

Android and iOS now expose the experimental stack modes through their native bridges, use mode-specific stage labels and select the SDR master on export/reopen. Build and physical-device verification are required.

Native read-only analyzer: up to 24 JPEG/PNG inputs, sequential decode and 640-pixel proxies, exact byte duplicate confirmation, conservative near-identity complete-link group suggestions, strict EXIF single-angle HDR/stack recommendations, cancellation. Multiple groups always require review until overlap geometry is verified. Not exposed in mobile UI yet; thresholds require real-photo validation.

Automatic analysis is integrated on both platforms, with duplicate exclusion, editable group assignment, bounded review thumbnails, and a verified proxy panorama recommendation. The mobile workflow builds main and tags and publishes commit-specific experimental releases after both builds pass. Real-device validation remains pending.

Rotational projection increment: dependency-free spherical/cylindrical strip compositor with explicit source intrinsics, camera-to-world rotations, validity masks and feather weights. Synthetic tests cover center rays, rear rejection, masks and rotated cameras. Automatic camera pose/focal solve, canvas estimation, project/UI integration and full 360 closure remain pending. No claim of native rotational panorama workflow yet.

Rotational geometry increment: known-focal pinhole camera rotation estimation from verified mutual RootSIFT matches, angular residual rejection, connected graph and loop consistency checks, and partial spherical/cylindrical canvas estimation with longitude wrap. Synthetic rotation/invalid-input tests added to CI. Focal length self-calibration, global bundle adjustment, polar/full-circle bounds and project/UI wiring remain pending. Sampled bounds are experimental, not a proof of complete coverage.

Native rotational projects now use HDRER4 with explicit focal-pixels/image-width calibration and projection choice. The saved five-stage pipeline shares one HDR response, estimates rotations, renders masked strips, persists camera geometry, and exports HDR/PNG. No automatic planar fallback. Added synthetic end-to-end tests for both partial projections and cancellation. Mobile UI/bridges, automatic focal calibration and global adjustment remain pending.

Mobile rotational project creation is now wired through JNI and Objective-C++/Swift with projection selection and explicit focal-ratio input validation. No automatic calibration or full-circle support yet.

Experimental automatic focal calibration estimates a shared normalized focal ratio from informative pure-rotation homographies, rejecting weak observability or excessive residual; zero requests auto and the resolved ratio is persisted in merge/focal.txt. Both mobile apps accept blank for auto. Weighted rotation graph refinement reduces chordal edge disagreement; this is not full bundle adjustment. Full-circle/polar coverage and real-data validation remain pending.

Rotational bounds now support verified horizontal 360-degree rings: camera footprint sampling must cover a continuous latitude, and the compositor uses an exact periodic longitude grid without a duplicate seam column. This is not full spherical pole-to-pole coverage or a guarantee of valid merged-pixel coverage; mask holes remain explicit. Synthetic camera-ring bounds tests added. End-to-end real 360 capture and closure validation remain pending.

Feature-level rotational bundle refinement now optimizes all camera poses jointly with fixed intrinsics, robust Huber ray residuals, SO(3) updates, bounded observations, damping and a fixed anchor. Synthetic unordered yaw/pitch multi-row regression added. This does not jointly optimize focal length, distortion, translations or depth; real multi-row validation remains pending.

Automatic rotational projects now refine one shared focal scale jointly with camera orientations using robust feature-ray residuals. Focal updates are bounded to 0.8–1.25 of the observable initialization; manual calibration remains fixed. Refined intrinsics drive canvas scale and composition and are persisted separately. Principal point, distortion, translation and depth are still fixed/unmodeled. Synthetic multi-row focal refinement test added; CI and real-world validation pending.

### Native overlap rejection
Planar and rotational compositors use a deterministic weighted radiance medoid and smooth rejection of inconsistent samples. Consistent overlap retains feather blending, explicit coverage and common scene-linear radiance. This reduces ghost averages, but is not a spatially optimized seam; exposure mismatch, moving objects, parallax and hard transitions can still cause artifacts. No per-view gains are applied.

### Graph-cut panorama seams
Grouped HDR projects estimate pairwise color-gradient graph-cut seams on a common projection proxy bounded to 384 pixels on its longest axis. Proxy log compression is used only for seam costs. Full-resolution rendering uses the seam label as a preferred radiance consensus observation when valid; actual coverage always comes from the full-resolution source masks. `merge/seam.txt` and `merge/seam.u8` record the proxy dimensions and source labels. The graph cut is not a globally optimal multi-label solution; periodic rings use duplicated longitude context during graph cuts, not an exact circular graph.

### Bounded multiband rendering
Four undecimated Laplacian bands use normalized Gaussian filtering of valid radiance and seam-selection weights. Full-resolution 256x32 tiles use 16-pixel halos, double precision accumulation, and exact source coverage. Sole-source pixels and invalid/unsupported reconstructions retain the verified baseline, without clipping or inventing coverage. `merge/multiband.txt` reports reconstructed pixel count. The filter is spatially finite, not a decimated pyramid, and verified horizontal 360-degree rings use wraparound halos.
