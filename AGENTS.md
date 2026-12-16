# Engineering rules

- Native Termux ARM64 without root or a display is the primary runtime. Desktop Linux is secondary.
- Prefer official Termux packages; never assume Linux manylinux wheels work on Android.
- Preserve originals. No silent resampling, clipping, output overwrite or fallback from true HDR to SDR.
- Treat imperfect handheld exposure brackets as a first-class HDR workflow, for both JPEG/PNG and supported RAW. Do not assume tripod alignment, equal EV spacing, or a static scene. Test camera shake, rotation, mild perspective/parallax, subject movement and partial coverage. Maintain sharp static detail, coherent local deghosting, explicit masks, and correct scene-linear exposure normalization. Report unverifiable alignment rather than silently accepting it. See docs/handheld-brackets.md.
- Maintain explicit masks, scene-linear float32 radiance, common camera response and exposure scale.
- Separate registration proxies from full-resolution rendering. No independent per-view tone mapping before a true HDR stitch.
- Distinguish planar prototype, spherical geometry, exposure fusion and true HDR in docs and CLI.
- Report unsupported codecs and ambiguous exposure metadata, rather than guessing.
- Run python -m unittest discover -s tests -v. Add synthetic and real-data regression coverage for every imaging change.
- Measure peak memory and elapsed time on real Android hardware before claiming Termux compatibility or performance. Document known defects and limitations in README.
- Keep processing offline and preserve user privacy. Avoid unnecessary packages, GUI runtimes and cloud services.

## Portable native core

- Preserve the existing Python/Termux application during native development; it is the reference implementation.
- Native kernels use C++17 and a versioned C ABI with caller-owned buffers, explicit BGR order and validity masks. Keep platform APIs out of core.
- No exceptions across the C boundary, no silent resolution changes, no automatic network access. Bound working memory by strips or tiles and keep full-resolution intermediate storage under application control.
- Compare every port against the Python reference using numerical tolerances and exact mask/statistic checks. Cross-compilation is not device validation.
- Personal deployment: Android signed APK, iOS ARM64 IPA with user-managed signing/SideStore; no mandatory store accounts or cloud rendering. Do not promise permanent iOS provisioning.

## Android UI guidance

- Consult Google's official Android skills at https://github.com/android/skills before Android changes. Install project skills with `android skills add --all --project=.` on a workstation with Android CLI; inspect with `android skills list --project=.`.
- Follow edge-to-edge inset ownership, Material 3 theme roles, accessible touch targets and adaptive window sizes. Keep the current pinned Compose dependencies unless a deliberate upgrade is verified.
- Preserve import/review/stage/export semantics. Test keyboard insets, dark/light themes, large font, landscape and tablet layouts; screenshot/device evidence is required before claiming visual verification.

- Imaging engine targets OpenCV 5.x (mobile and native CI pinned to 5.1.0). Do not downgrade to OpenCV 4 to work around failures.
