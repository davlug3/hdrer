# HDRer Flutter migration

Shared Flutter UI and Dart FFI client for the existing HDRer C ABI. This branch is experimental: no replacement of the existing native apps yet.

The Flutter studio uses a 5-window workspace architecture (**Projects**, **Import**, **HDR Merge**, **Stitch**, **Export**) paired with an **Organize** modal (with reviewed angle assignments and **Use groups**), a Lightroom-style pre-process edit view (`PhotoEditView`), a photo viewer (`PhotoViewScreen`), and full-screen **Pro Camera** with a collapsible HUD and focus quick-options. Multi-select photo import uses `FileType.custom` with image extensions (`jpg`, `jpeg`, `png`) for standard workflows and RAW extensions (`dng`, `nef`, `arw`, `cr2`, `cr3`, `raf`) for RAW workflows. It supports explicit/organized angle imports, grouped HDR / rotational projects, SDR stacks, RAW Pro Camera capture (Camera2 on Android, AVFoundation on iOS), Saved captures management, calibrated lens profile presets, project reopening, stage progress, cancellation, and confirmed generated-stage resets.

Remaining: physical Android/iOS device validation (including real-camera RAW brackets, moving subjects, memory limits, and timing), iOS CI runner symbol verification, automatic photo grouping polish, additional tests, and signed release builds. Native project operations run in worker isolates. The cancellation marker belongs to the project and is cleared before/after a stage. The native engine retains ownership of transactional stage publication.

Do not ship until device validation and feature parity. Flutter and package versions are provisional until the SDK resolves the dependencies and the lockfile is committed.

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

- Run `python core/tests/raw_project.py /path/to/libhdrer_core.so` for synthetic DNG brackets, masks, rotation, stacks, cancellation, integrity and a two-angle panorama.
- Run `python core/tests/raw_camera.py /path/to/libhdrer_core.so /path/to/iss030e122639.NEF native/hdrer-raw-decode` with the [rawpy Nikon D3S sample](https://github.com/letmaik/rawpy/blob/main/test/iss030e122639.NEF). This checks development against the Termux reference using a repeated single capture. It does not establish real bracket or panorama quality.

For the additional camera checks, substitute the matching original from [raw.pixls.us](https://raw.pixls.us/) using the sample ID above. Sony ILCE-7S sample 1582 lacks aperture data and tests rejection. The test verifies the file SHA-256 before decoding. It checks dimensions, decoder selection and the 95th percentile of absolute channel error on sampled midtones after daylight gain normalization. The threshold is 0.002 on a 0–1 scale. Samples remain outside the repository.

Real-camera DNG brackets, moving subjects, memory limits, iOS CI runner symbol checks and iPhone validation remain pending.
