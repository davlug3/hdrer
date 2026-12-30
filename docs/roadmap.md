# HDRer development roadmap

Primary objective: best defensible image quality from arbitrary handheld exposures, with native ARM64 Termux as the required deployment target. Classical CPU computer vision is the default; optional learned methods must be benchmarked against it. Preserve originals and disclose degraded output.

| Phase | Deliverables | Release gate |
| --- | --- | --- |
| P0 Ingest | Read-only EXIF, hashes, RAW/JPEG pairing, orientation, visual graph grouping, exposure diagnostics and editable report | Shuffled sets, missing metadata, duplicates, uneven brackets, ambiguous adjacent views |
| P1 Registration | Lens profiles, global homography/affine registration, subpixel refinement, local mesh/flow, valid masks, blur and rolling-shutter diagnostics | Known synthetic transforms and real handheld brackets; choose least complex adequate model |
| P2 Radiance | Shared response or linear RAW, exposure inference, noise/saturation weights, motion masks, reference-region fallback, confidence maps | Scene-linear fidelity, highlight preservation, moving objects, no invented detail |
| P3 Panorama | Global camera graph, robust bundle adjustment, lens correction, loop closure, horizon leveling, rectilinear/cylindrical/spherical output, parallax-aware seams | Multi-row/360 datasets, connected coverage, reprojection and seam metrics |
| P4 Quality | Residual alignment, ghosting, clipping, seam and sharpness checks; bounded alternative retries; honest failure/partial report | Test every fallback; no silent frame rejection or SDR substitution |
| P5 Rendering | Disk-backed float tiles, halo blending, memory/disk planning, resumable checkpoints, cancellation, adaptive thread limits and thermal/resource diagnostics | Benchmark 24/48/100+ MP where device permits; verify tile equivalence and interruption recovery |
| P6 Export | EXR float32, Radiance RGBE, 16-bit TIFF/PNG, JPEG, global tone mapping, color-managed exports; optional Ultra HDR gain map and GPano | Round-trip precision, profile correctness, projection metadata and Android display compatibility |
| P7 UI | Localhost browser UI, import, contact sheets, group corrections, progress and logs, interactive previews, output controls | Android browser workflow, private localhost binding, safe path handling and accessibility |
| P8 Validation | Native install, synthetic and licensed real-data tests, performance and quality comparison to established tools | Actual ARM64 device runs and reproducible quality report |

## Quality policy

- A successful solver is not proof of good alignment. Check spatial support, residuals, valid coverage and occlusion.
- Retry progressively from global transforms to constrained local refinement, then select consistent regions or reference exposures. Bound retries and preserve diagnostic evidence.
- Keep sensor noise, display tone mapping and scene radiance distinct. Do not imply that optional super-resolution restores genuinely unobserved detail.
- Preserve color and linear precision. Optional denoising and multi-frame detail recovery must not compromise textures or fabricate content.
- Preserve projection and crop metadata; no invented missing panorama coverage.
- Estimate disk and RAM before full-resolution work; never silently resize.
- Treat RAW/JPEG decoding, hardware support and codec capabilities as runtime-verified, not assumed.

## Current status

- Shared handheld alignment: RootSIFT, AKAZE fallback, independently verified phase translation, similarity/affine/homography selection, bounded ECC refinement, alternate references and verified intermediary recovery. RAW and JPEG stack/HDR engines share retry planning. Confidence-gated bilinear residual mesh added with coherent local controls, strain/coverage checks and optical-flow fallback. Real handheld calibration, depth-discontinuity handling and inter-angle panorama mesh optimization remain pending.

- General SDR Stack Merge: reference-preserving noise reduction, observed majority consensus moving-object removal, stricter clean plate and automatic consensus; JPEG/PNG and developed RAW, single/multiple angle groups, global handheld registration and validity masks. Guarded local flow for noise reduction only, to retain motion evidence in consensus modes. Semantic segmentation, strong parallax handling, RAW group review and real-camera validation pending.

- P0 partial: visual grouping, exact-file duplicates, EXIF diagnostics; approximate exposure inference is available in a separate experimental mode.
- P1 partial: sharpness/exposure scoring, feature-based similarity and homography selection, validity masks, geometric rejection. Optional guarded residual optical flow with strip-based warping is integrated. Explicit calibrated post-merge lens correction is available; pre-registration correction, mesh and rolling-shutter correction pending.
- P2 partial: strict shared calibrated-response radiance, inverse-variance masked weighting with Tukey deghosting/feathering; experimental native LibRaw fixed-camera linear HDR pipeline added; sensor profile v2 ingestion shipped; real-camera RAW validation pending.
- P3 partial: planar graph, global rotational bundle adjustment, cylindrical/partial spherical output and optional horizon correction. Graph-cut seam masks and masked float Laplacian multiband blending available. Full 360 loop closure, strong parallax handling and lens calibration pending.
- P4 partial: geometric checks, motion/coverage metrics and explicit rejection reports. Local-warp and graph-cut fallbacks are reported. Quantitative seam assessment and adaptive retries pending.
- P5 partial: disk-backed tiled planar composition and disk-backed rotational accumulation. Strip-based local warp, RAW merge and tone mapping reduce intermediate allocations. Full-frame source decode/export still allocate RAM; atomic completed-angle cache available; atomic cancel token + per-stage telemetry shipped; full-render resume and thermal controls pending.
- P6 partial: Radiance/EXR master (codec dependent; EXR half + `whiteLuminance`, RGBE metadata/scaling shipped), 16-bit PNG/TIFF preview, native DNG writer. Ultra HDR gain-map computation shipped (MPF embedding pending); GPano pending.
- P7 application direction: Flutter is the sole supported Studio application. The retired Python web interface is removed; remaining Python modules are processing engines, diagnostics and test support.
- P8 partial: desktop regression CI; native Android validation, real photo datasets and quality/performance benchmarks pending.

Next: real handheld bracket evaluation, exposure calibration and robust grouping, parallax-aware alignment/seams, full 360 closure, color management, automatic lens calibration and full-render resume. Keep quality claims tied to test evidence.

See [automatic workflow](automatic-workflow.md).
