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

- P0 partial: candidate visual grouping, exact-file hash duplicate reporting, EXIF metadata and nominal exposure diagnostics.
- Baseline CLI: static 8-bit HDR merge, SDR panorama and limited planar float HDR stitch.
- P1–P8 not complete. Termux execution and real-data calibration are not yet verified.
- Next: reproducible baseline test run, orientation and exposure compatibility validation, then robust masked handheld alignment and end-to-end automatic rendering.

See [automatic workflow](automatic-workflow.md).
