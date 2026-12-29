# Imperfect handheld brackets — core quality requirement

HDRer must support real handheld exposure brackets, not merely tripod-perfect inputs. This is a product requirement for individual-angle HDR merge and grouped HDR panorama workflows, covering JPEG/PNG with trustworthy exposure metadata and supported camera RAW. Output quality takes precedence over processing speed. OpenCV stays at 5.1; LibRaw and processing remain offline.

## Expected behavior

- Handle small-to-moderate camera translation in the image plane, roll, mild perspective differences and subpixel shifts. Different focal lengths, extreme perspective and insufficient overlap must produce an explicit warning or rejection, not invented alignment.
- Use measured shutter times, including irregular EV intervals and unordered captures. Keep one sensor/lens/photometric calibration; changing ISO/aperture, inconsistent camera processing, or unknown metadata must be rejected or explicitly modeled before acceptance. Never guess exposure values.
- Preserve sharp signage, foliage and structural edges. Use geometrically verified global registration and confidence-gated local residual alignment, not unrestricted motion warps or artificial sharpening.
- Separate camera geometry from subject movement and depth/parallax. Protect moving people, vehicles, foliage and water with spatially coherent source selection, occlusion-aware confidence and explicit valid coverage.
- Preserve highlight/shadow detail, common scene-linear radiance, source resolution and originals. Raise a warning for unsupported or unobservable regions. Do not fall back silently to SDR.
- Keep cancellation, resource bounds and stage recovery. Provide per-frame alignment, reference selection, overlap, residual error, motion, saturation and coverage diagnostics.

## Current implementation and gaps

The native bracket path estimates similarity/affine/homography from mutual RootSIFT features with geometric checks, or a verified phase-translation fallback. It ranks reference frames, retries candidates and warps with validity masks. JPEG/PNG and RAW have separate radiance merge/deghosting implementations. Panorama local seam/mesh refinement is distinct from within-bracket registration. Full-resolution scene-linear samples remain the master.

A single global transform cannot explain depth-dependent parallax, independently moving subjects, or rolling-shutter distortion. The current hard spatial motion/anchor decisions can produce transitions around fine edges. The displayed screenshot suggests halos/tonal patches but does not establish which stage caused them. Do not claim these defects are fixed without comparing the original bracket, aligned frames, coverage/motion masks, linear master and display preview.

## Acceptance and development sequence

1. Establish repeatable synthetic and real handheld datasets. Include uneven exposure spacing, rotation, mild perspective/translation, local moving foreground, low texture, deep shadows, saturated highlights and incomplete overlap. Start with moderate global motion; expand to depth-dependent parallax and rolling shutter separately.
2. Measure full-resolution static-landmark reprojection error (median and 95th percentile) and overlap. Add multi-scale alignment refinement and local confidence/occlusion checks; compare against global-only baseline. Reject unverifiable local corrections.
3. Evaluate static-region radiance error and edge preservation against known ground truth. Test exposure-normalized deghosting with moving subjects and no single fully usable exposure. Record motion-mask consistency, ghosting, clipped/missing observations and any coverage sacrifice; don't count inpainted or invented pixels as coverage.
4. Compare linear-master and exposure-adjusted preview crops to distinguish merge artifacts from display/tone-mapping artifacts. Review fine texture and local color transitions at 100% zoom; verify no destructive preview changes. Add real RAW and JPEG samples with permission and keep private originals outside the repository.
5. Run Python regressions, native OpenCV 5.1/LibRaw tests and Android/iOS CI. Verify actual handset output, memory/elapsed time, preview responsiveness and failure messages before labeling the workflow device-validated.

The new deterministic native geometry fixture establishes a limited baseline for translation/rotation/perspective, irregular exposure and a moving occluder; it is not a passing criterion for local parallax or full deghosting quality. Device quality validation is pending.

## Quality-mode implementation increment

- For new high-quality HDR renders, estimate a bounded local residual field on masked 1400-pixel registration proxies after global alignment. The existing unique, bidirectional textured patch matches and neighboring-control agreement gate any corrections. Unsupported/ambiguous regions retain the global transform. Record supported controls next to each non-reference frame in `register/<frame>/bracket-local.txt`.
- Apply the inverse combined global/local mapping directly to original JPEG/PNG pixels or developed RAW linear samples, with strip-bounded remapping. RAW geometric coverage and interpolation-safe sensor validity remain separate. Legacy jobs and explicit SDR stacks preserve global-only registration.
- Protect the detected motion core and immediate neighbors. Feather the outer two rings only when normalized radiances agree; inconsistent observations still use conservatively selected anchors. Legacy C ABI merge semantics are unchanged. In RAW, the feather uses only radiometrically compatible observations.
- Flutter registration cache keys now use version 2, preventing old global-only cache seeds from being reused by newly rendered projects. Previously completed renders and originals remain intact.

Validation: synthetic local depth shift fixture compares global and quality-mode registered radiance disagreement and coverage; a dependency-free native test checks motion core, compatible outer feather, and strip independence. Full OpenCV/LibRaw CI, full-resolution real bracket comparison, physical device performance, and user image diagnosis remain necessary. This is bounded local residual correction, not dense depth estimation or a guarantee of correcting arbitrary moving subjects.

## Adjustable HDR processing and comparison

Studio exposes per-angle HDR processing settings on each HDR Merge card and from an angle's full-screen viewer. Stitch controls final panorama display exposure separately. Local alignment strength scales only the verified residual warp (0% leaves verified global alignment); motion tolerance scales JPEG log-stop and RAW radiometric rejection thresholds (0.5–2×); feathering controls the compatible outer motion transition. These are not generic sharpening or blur controls. Output exposure (-3 to +3 EV) affects the full-resolution tone-mapped PNG and TIFF, not scene-linear HDR/EXR. The viewer's separate exposure slider is a temporary relative offset.

Changing settings invalidates only the affected angle and the dependent panorama, keeps the previous angle preview for comparison, and requires a new render. Groups retain independent geometry, deghosting, and feather settings during panorama reconstruction. Per-angle output exposure applies only to standalone PNG/TIFF, not the scene-linear panorama. Geometry settings participate in the registration cache key; merge and tone settings participate in the render key. Legacy projects retain defaults. SDR/direct stitching does not consume HDR tuning.

Angle comparison supports any original bracket (RAW developed offline by LibRaw) or the previous complete merge, with linked relative zoom and pan. Original camera framing can differ: this is a visual comparison, not an aligned pixel-difference measurement. Two full-resolution decodes may increase memory usage; real device responsiveness and artifact diagnosis remain to be verified.

### Merge algorithm choices

- **Reference deghost:** existing v30 method; reference preference for moving objects, useful when subject timing matters or only two usable exposures remain.
- **Consensus deghost:** recommended for new projects with three or more exposures. In contested regions, a real usable observation supported by a strict majority may replace an outlier reference. Ambiguous or two-frame cases retain the reference. JPEG compares normalized channel log stops, RAW compares normalized RGB disagreement with a noise floor. This is bounded per-pixel majority evidence with the existing spatial motion halo, not dense optical flow, temporal segmentation, or a guarantee of artifact-free results.
- **Static weighted HDR:** explicitly disables motion rejection while retaining valid exposure-weighted scene-linear fusion and clipping/coverage rules. Intended for motionless subjects. Moving objects can ghost.

Versioned `brackets.v2` stores rows in group order and a single final display EV. The native C ABI defaults and legacy `bracket.v1` remain compatible. Synthetic regression tests exercise a reference outlier, two-frame ambiguity, the static blend, group validation and RAW integration. Actual user samples and physical-device quality/performance are still pending.

### General image compositing

Each angle can select a true HDR method or a display-composite method: average, majority, clean plate, additive sum, lighten, darken, median, well-exposed weighted blending, or screen. Average/majority/clean plate preserve their equal-exposure metadata requirement. New JPEG/PNG composite operators do not require exposure metadata, and do not claim radiance recovery. RAW composites require supported LibRaw inputs and a compatible measured camera profile. All retain verified registration and masks. The well-exposed blend is per-pixel weighting, not multiscale Mertens fusion. Additive float buffers can exceed 1; PNG/TIFF clamp explicitly at display exposure and float EXR preserves the sum. Composite panoramas rebuild every angle with its selected mode and stitch float buffers, then produce 16-bit PNG instead of a Radiance HDR master. Mixed true-HDR and display-composite angles are blocked from the same panorama. Per-angle display EV remains separate from panorama display EV. Real handheld validation remains pending.

### Residual alignment and consensus limits

Local bracket and panorama mesh matches must have an interior, distinct correlation peak in both directions. A competing peak outside the immediate 3×3 neighborhood within 0.045 of the maximum disqualifies the match. Repeated textures can therefore yield fewer local corrections.

Consensus deghost compares each usable pair once. A stronger strict majority can replace even a partially supported reference. The preferred sample wins equal support when tied for first. Otherwise equal leading candidates use exposure quality. This operates on real observations before edits and cannot reconstruct an unseen background. A moving subject present in most frames may remain.
