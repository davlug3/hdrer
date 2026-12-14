# Automatic handheld HDR panorama

## User contract

Capture outside HDRer in any camera app. Import a folder or select files in arbitrary order. No tripod, fixed bracket count, filename convention, manually authored manifest, or capture integration is required for the target workflow. The best-quality mode is the default. Users can inspect and correct groups, but manual grouping must never be mandatory for confident cases.

## Stages

1. Inventory: content hashes, EXIF orientation, shutter, aperture, ISO, focal length, lens, camera, time, and RAW/JPEG identity. Preserve originals. Detect duplicate files and RAW+JPEG representations. Missing metadata is explicit, not silently fabricated.
2. Build exposure-robust matching proxies (orientation-corrected, local contrast and gradient normalization, feature pyramids). Match across capture order using a graph; use mutual feature matches, robust geometric estimation, spatial support, symmetric overlap, image-center displacement, rotation and scale. Separate same-angle evidence from adjacent-angle evidence. Avoid transitive chaining of neighboring positions; use complete-link or medoid constraints and split ambiguous clusters. Metadata/time only corroborate geometry, never override it. Expose groups, outliers, pair diagnostics and ambiguity.
3. Choose a sharp, usable reference per group based on clipping, blur, overlap and geometric centrality. Use other exposures if the nominal middle frame is blurred. Estimate lens corrections and global subpixel registration, then local deformation/flow with occlusion, forward/backward and residual checks. Keep per-frame valid masks. Do not warp moving objects into unnatural geometry.
4. Reconstruct radiance on a shared photometric scale. RAW: linearized, black-level corrected, noise-aware merging. Encoded images: estimate shared response for compatible camera settings, with explicit limitations for computational HDR and local tone mapping. Derive relative exposure from shutter, aperture and ISO with model-specific calibration; infer missing ratios robustly from aligned static unsaturated pixels only when identifiable. Never assume unknown ratios or falsely label exposure fusion as true HDR. Mask saturation, underexposure, motion and bad registration; prefer a single usable frame in inconsistent regions. Preserve coverage and record effective exposure count and confidence. Uneven bracket counts and singleton angles are allowed; singleton coverage cannot recover clipped data.
5. Solve a connected global camera graph from reference images, preserving all reliable control points from bracket members where helpful. Bundle adjustment, focal length/distortion calibration, loop closure, horizon leveling, projection selection (rectilinear, cylindrical, spherical) and robust parallax-aware seam placement. Do not assume left-to-right order or one row. Reject or report disconnected components rather than inventing missing geometry.
6. Warp HDR radiance and coverage masks into the panorama, robust overlap exposure/color correction, seam optimization and float multiband blending. Avoid repeated resampling by composing transforms when possible. Resolve near-field parallax using local warps only when justified; otherwise pick a coherent source region or report failure. Never tone-map individual angles before HDR stitching.
7. Render bounded-memory full-resolution tiles with halo; use cached proxies and resumable disk-backed intermediates. Estimate RAM/disk, limit threads, do not silently reduce output resolution. Preserve float master and produce globally tone-mapped 16-bit and JPEG previews.

## Graceful degradation

- Ambiguous grouping: retain separate candidate groups and report uncertainty.
- Missing EXIF: visual grouping still works; infer relative exposure only with strong photometric evidence, otherwise ask for an override or offer explicitly SDR fusion.
- Extreme blur, clipping, motion or parallax: reject unsafe frame/region with a reason; preserve useful inputs.
- Single exposure at a viewing angle: retain as coverage, flag limited range.
- Disconnected panorama: produce a report with components; never silently discard images.
- No common usable exposure or insufficient overlap: report that a high-quality result is impossible.
- Best effort means best defensible image, not fabricated content or unlimited RAM.

## Intended UX

    hdrer import /path/to/photos --project my-panorama
    hdrer analyze my-panorama
    hdrer render my-panorama --quality best --output panorama.exr

One-shot shortcut: hdrer auto /path/to/photos -o panorama.exr. These are target interfaces, not shipped commands. The initial analyze prototype is a separate script.

## Release tests

Randomized input order; 2/3/5-exposure groups; uneven brackets and missing middle exposure; repeated panorama passes; adjacent angles with high overlap; identical metadata on different views; missing EXIF; mixed orientations; duplicate RAW/JPEG; dark/bright matching; handheld translation/rotation, blur and rolling shutter; moving foliage/people; indoor near-field parallax; multi-row and 360 loop closure; disconnected sets; high resolution on ARM64 Termux. Measure group precision/recall, registration residuals, ghosting, seam quality, radiance fidelity, completeness, peak RSS/disk and time. Document thresholds from representative data, not invented guarantees.

References: https://hugin.sourceforge.io/docs/manual/Align_a_stack_of_photos.html and https://hugin.sourceforge.io/docs/manual/Bracketing.html .
