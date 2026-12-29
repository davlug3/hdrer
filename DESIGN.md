# HDRer — Professional Imaging Platform Design

Status: target UX and technical interaction design, not implementation claims. SPECIFICATION.md is authoritative; AGENTS.md governs engineering. This document retains the existing visual system and adapts it to imaging workflows. Repository audit and acceptance roadmap remain prerequisites to implementation.

## 1. Visual Philosophy & Design Identity

The interface is engineered for deep, sustained creative and technical immersion across desktop workstations, tablets, and mobile screens. It pairs the structural precision of a pro-grade studio tool—docked/adaptive panes, capture sequences, filmstrips and processing graphs, and inspector controls—with a distinct, high-craft color identity inspired by **low-light analog signal benches, warm tungsten indicators, and deep nocturnal slate**.

```
          [ Nocturnal Slate Shell (#0E1116 - #1A202A) ]
                        ↓                 ↓
[ Quiet Structural Chrome ]        [ High-Signal Content & Focus ]
- Muted Steel Text (#8E9BAE)       - Signal Amber/Gold (#F59E0B) Focus
- Hairline Dividers (#232B38)      - Vivid Multi-Channel Track Accents
- Adaptive Layout Density          - Crisp Playhead & Scrubber Needle

```

* **Nocturnal Signal Theme**: Instead of flat neutral greys, surfaces use cool midnight-slate undertones that feel calm and tactile over long sessions while letting bright media, waveforms, and charts stand out cleanly.
* **Content-First Hierarchy**: Chrome stays quiet and recessed so visual media, timelines, and live previews command attention.
* **Adaptive Density**: Scales cleanly from multi-pane desktop workstations to touch-friendly tablet and mobile studios without losing precision or spatial clarity.

---

## 2. Unique Color System & Palette

### 2.1 Core Neutral Surface Hierarchy (Midnight Slate)

| Token | Hex Value | Purpose / Usage |
| --- | --- | --- |
| `surface-bg-deep` | `#0B0E13` | Outer workspace void, canvas letterbox surround, modal backdrops |
| `surface-bg-base` | `#12161F` | Primary panel backgrounds, top/bottom bars, drawer shells |
| `surface-bg-panel` | `#191F2C` | Active inspector cards, tab bodies, grouped control blocks |
| `surface-bg-input` | `#0F131B` | Inputs, dropdown wells, search bars, track header wells |
| `surface-border` | `#242C3A` | Panel dividers, card outlines, structural hairlines |
| `surface-border-light` | `#333E52` | Elevated sheet edges, active hover borders, internal dividers |

### 2.2 Brand & Interactive Accents (Signal Amber & Electric Cobalt)

| Token | Hex Value | Purpose / Usage |
| --- | --- | --- |
| `accent-primary` | `#F59E0B` | Primary active indicator, playhead needle, active tab underline, key focus ring |
| `accent-primary-hover` | `#FBBF24` | Hover/press highlight on primary controls and active scrubbers |
| `accent-primary-soft` | `#2B2110` | Warm low-glare fill for selected items, active badges, and focal highlights |
| `accent-secondary` | `#38BDF8` | Secondary selection/focus state, alternate cursor, sync/link indicators |
| `accent-success` | `#10B981` | Nominal/safe levels, active status, completed operations |
| `accent-warning` | `#FB923C` | Elevated load, near-threshold warnings, trim alerts |
| `accent-danger` | `#F43F5E` | Clipping/peak alerts, destructive actions, mute/record states |

### 2.3 Semantic Content / Channel Colors

Designed for immediate visual separation across capture groups, layers, tags, or data streams:

| Token | Hex Value | Semantic Association |
| --- | --- | --- |
| `channel-cobalt` | `#2563EB` | Primary Visual / Main Stream A |
| `channel-cyan` | `#0891B2` | Secondary Visual / Overlay / Stream B |
| `channel-emerald` | `#059669` | Primary Audio / Dialogue / Core Telemetry |
| `channel-lime` | `#65A30D` | Effects / Aux / Secondary Signals |
| `channel-violet` | `#7C3AED` | Music / Ambient / Background Layers |
| `channel-coral` | `#E11D48` | Annotations / Markers / Priority Flags |

### 2.4 Typography & Text Colors

| Token | Hex Value | Usage |
| --- | --- | --- |
| `text-primary` | `#F1F5F9` | Active titles, selected labels, primary readouts |
| `text-secondary` | `#94A3B8` | Inactive tabs, property labels, secondary metadata |
| `text-muted` | `#5A677D` | Disabled controls, placeholders, unit suffixes (`dB`, `fps`, `ms`) |
| `text-accent` | `#FBBF24` | Active timecodes, focal numeric values, highlighted indices |

---

## 3. Typography & Responsive Sizing Scale

Built on a crisp geometric sans-serif (*Inter*, *Plus Jakarta Sans*, *SF Pro Display*) paired with a tabular monospace face (*JetBrains Mono*, *SF Mono*) so timecodes, counters, and scrubbable numbers never shift horizontally during live updates.

### 3.1 Fluid / Responsive Scale

| Token | Desktop (`>= 1024px`) | Tablet & Mobile (`< 1024px`) | Weight | Usage |
| --- | --- | --- | --- | --- |
| `font-caption-xs` | `10px` / `12px` | `11px` / `14px` | Medium | Track tags, uppercase micro-labels |
| `font-body-xs` | `11px` / `14px` | `12px` / `16px` | Regular | Timestamps, secondary metadata |
| `font-body-sm` | `12px` / `16px` | `14px` / `20px` | Regular | Default body copy, list rows, inputs |
| `font-label-sm` | `12px` / `16px` | `13px` / `18px` | Medium | Field labels, inactive tabs |
| `font-mono-sm` | `12px` / `16px` | `13px` / `18px` | Monospace | Timecodes, values, coordinates |
| `font-header-sm` | `13px` / `18px` | `15px` / `20px` | Semibold | Panel titles, inspector sections |
| `font-header-md` | `15px` / `20px` | `17px` / `22px` | Semibold | Dialog and bottom-sheet headers |

---

## 4. Responsive Breakpoints & Adaptive Layout Architecture

### 4.1 Breakpoint Matrix

| Tier | Viewport Width | Layout Paradigm | Primary Navigation | Inspector / Secondary Panels |
| --- | --- | --- | --- | --- |
| **Desktop** | `>= 1024px` | Multi-pane docked grid (`0px` gap) | Top bar + workspace switcher | Fixed left asset browser + fixed right inspector |
| **Tablet** | `768px – 1023px` | Split-pane hybrid (Canvas + Filmstrip) | Compact top bar + rail toggles | Collapsible side drawers (`320px`) |
| **Mobile** | `< 768px` | Stacked vertical studio | Compact top bar + bottom dock | Contextual bottom sheets (`40%` / `85%`) |

### 4.2 Desktop Layout (`>= 1024px`)

```
+-----------------------------------------------------------------------+
| [Global Bar & Workspace Switcher]                   [Primary Action]  |
+-----------------------------------------------------------------------+
| [Left Pane]         | [Center Pane]             | [Right Pane]        |
| Library / File Tree | Primary Viewport / Canvas | Inspector & Controls|
+-----------------------------------------------------------------------+
| [Bottom Pane: Filmstrip / Stage Queue]         [Level Meter] |
+-----------------------------------------------------------------------+

```

### 4.3 Tablet Layout (`768px – 1023px`)

* Keeps the **Viewport/Canvas** and **Filmstrip / Stage Queue** visible in a vertical split.
* Collapses side browsers and inspectors into `48px` edge rails that expand into `#12161F` drawers with `#333E52` borders on tap.

### 4.4 Mobile Layout (`< 768px`)

```
+-------------------------------+
| [<] Project_Name   [Action]   |  <- Compact Top Bar (48px)
+-------------------------------+
|                               |
|   Primary Viewport / Canvas   |  <- Top stage (30% - 35% height)
|                               |
+-------------------------------+
| [00:09:13]  [ |<  |>  >| ]    |  <- Viewer / Compare Controls (44px)
+-------------------------------+
| [A1] [Frame][Frame][Frame]   |
| [A2] [Frame][Frame][Frame]   |  <- Filmstrip / Job List (35% - 40% height)
| [Job] [Alignment  65%]      |
+-------------------------------+
| [Library] [Process] [Edit]   |  <- Bottom Tool Switcher (56px)
+-------------------------------+

```

* Selecting a tool or filmstrip item opens a bottom sheet (`#12161F`, `12px` top radius) over the lower workspace while keeping the top viewport visible for real-time feedback.

---

## 5. Touch & Ergonomic Component Specs

* **Touch Targets**: All interactive buttons, track toggles, and tabs provide at least a `44px × 44px` hit area on `< 1024px` screens while keeping visual icons compact (`16px–20px`).
* **Sliders & Scrubbers**: Desktop uses a `4px` track and `12px` thumb with click-drag numeric scrubbing; tablet and mobile use a `6px` track, `20px` thumb, and tap-to-open precision input.
* **Filmstrip Items & Group Headers**: Selected segments show a `1.5px` `#F59E0B` border and `#2B2110` tint shift, with `12px` edge handles on touch screens. Track headers scale from `180px` (desktop) to `96px` (tablet) to a `44px` sticky badge gutter (mobile).
* **Dialogs vs. Bottom Sheets**: Centered modals (`#12161F`, `1px solid #333E52`, `4px` radius) appear on desktop; mobile converts them into drag-dismissible bottom sheets with a top grab bar.

---

## 6. Interaction States & Gesture Guidelines

### 6.1 Universal State Matrix

| State | Surface Background | Border | Text | Key Indicator |
| --- | --- | --- | --- | --- |
| **Default** | `#191F2C` | `#242C3A` | `#94A3B8` | — |
| **Hover (Pointer)** | `#202838` | `#333E52` | `#F1F5F9` | Subtle slate lift |
| **Pressed (Touch)** | `#263042` | `#F59E0B` | `#FFFFFF` | Amber edge highlight + slight press scale |
| **Active / Selected** | `#2B2110` | `#F59E0B` | `#FFFFFF` | Amber accent border + warm tint |
| **Disabled** | `#12161F` | `#1C222E` | `#5A677D` | `40%` opacity |

### 6.2 Gestures & Transitions

* **Filmstrip & Canvas**: Support wheel pan/zoom and drag scrubbing on desktop; support single-finger pan, two-finger pinch-zoom, and long-press drag reordering on touch devices.
* **Safe Areas**: Honor `Flutter SafeArea and MediaQuery viewPadding` and inset horizontal scroll tracks slightly from screen edges to prevent OS back-gesture conflicts.
* **Motion**: Use fast, crisp transitions (`120ms ease-out` for states; `220ms cubic-bezier(0.2, 0.8, 0.2, 1)` for drawers and sheets).


## 7. Workspace architecture and navigation (specification §§1, 21, 26–27)

Eight first-class destinations: Camera, Library, Files, Projects, Processing, Editor, Task Queue and Settings. On phones use a bottom dock for Camera, Library, Projects and Processing, with an accessible More destination for the remainder; on tablets use a rail and contextual drawers; desktop-sized layouts use the existing docked shell. Preserve project context and navigation state. Camera and full-screen viewer override the generic split layout to maximize the image. A timeline is contextual to video playback, capture sequences and time-lapse, not a mandatory audio/video editing workspace.

| Destination | Primary content | Contextual inspector/actions |
|---|---|---|
| Camera | Live viewfinder | Capture mode, exposure, lens, monitoring, format |
| Library | Virtualized grid/list/filmstrip | Metadata, tags, ratings, collections |
| Files | Folder tree and file list | Selection, storage, conflicts, batch operations |
| Projects | Project cards and source groups | Versions, dependencies, archive/relink |
| Processing | Stage graph, angle groups, preview | Algorithm parameters, overrides, queue |
| Editor | Image canvas and comparison | Non-destructive adjustments and masks |
| Task Queue | Active and historical jobs | Logs, resources, retry/cancel/resume |
| Settings | Categorized preferences | Capabilities, budgets, presets, storage |

Basic mode exposes recommended defaults with explanations; advanced mode exposes precise controls without changing the underlying processing model. Persist workspace preferences separately from project parameters.

## 8. Professional camera and video (specification §§2–7)

Full-screen viewfinder with top status strip (format, resolution, battery, storage, thermal), side or bottom exposure controls, lens selector, mode selector, shutter/record button and last-capture review. In landscape move controls to the reachable side; respect safe areas. Keep overlays independent of the recorded signal.

- Exposure inspector: ISO, shutter duration/angle, EV, aperture, metering, focus distance, AF/tracking, WB temperature/tint, locks, zoom, flash/torch and stabilization. Independent Auto/Manual selectors only where supported; numeric entry, increments, presets and reset. Show requested versus measured values where available.
- Capture mode sheet: single, burst/continuous, exposure/focus/ISO/WB brackets, HDR/fusion, panorama/HDR panorama, focus stacking, super-resolution, noise reduction, long exposure/light trails, interval and time-lapse. Custom sequence editor shows ordered frames, parameter changes and estimated storage. Guided panorama shows overlap, angle completion, retake and missing-frame state without assuming tripod capture.
- Format inspector separates native capture from conversion; show supported resolutions, aspect ratios, compression, bit depth, color space, transfer function and chroma. RAW pairs are grouped assets. Enumerate JPEG, PNG, HEIF, TIFF, DNG, ProRAW, AVIF, EXR, Radiance HDR and JPEG XL according to actual capability.
- Video inspector negotiates complete codec/container/resolution/FPS/bitrate/GOP/profile/level/bit-depth/chroma/color/stabilization/audio combinations. Expose AVC, HEVC, AV1, ProRes and RAW only when supported; MP4/MOV/MKV likewise. SDR/HDR/HLG/PQ/Log, orientation, slow motion, desqueeze, microphone source/gain/codec/sample rate/channels/bitrate are conditional. Lock settings that cannot change during recording and explain why.
- Monitoring drawer: RGB/luma histogram, waveform, parade, vectorscope, false color, zebras, peaking, magnification, clipping, exposure meter, level/horizon, grids, frame/safe-area guides, LUT, audio meters and remaining recording time. Label signal domain, range and transfer function; scopes must not imply RAW clipping from a display-only signal.
- Capability states: discovering, supported, unsupported with reason, combination rejected, permission denied, interrupted and recovering. Never silently substitute settings. Show final recorded metadata and mismatches in review.

## 9. Processing studio (specification §§8–14, 24–25)

Use a stage graph with a preview and per-angle filmstrip. Stages: import/capture → metadata → grouping → RAW preparation → alignment → merging → noise reduction → panorama registration → seam optimization → stitching/blending → color development → tone mapping → export. Branches and optional stages depend on the selected operation; a single image need not run panorama or HDR stages.

Each stage card shows prerequisites, status (not run, queued, running, completed, stale, skipped, failed, canceled), elapsed time, progress, output preview and diagnostics. Run/rerun/skip/cancel/resume only when valid; explain blocked actions. Show affected downstream results before invalidating them. Reuse valid cached intermediates. Distinguish preview resolution from final output; never silently lower final quality.

- RAW preparation inspector exposes black/white levels, bad pixels, demosaic, WB, highlight recovery, camera profile, lens shading/distortion/chromatic aberration, noise and exposure controls. Preserve original RAW and scene-linear data.
- Alignment inspector: automatic or selectable phase correlation, ECC, ORB/AKAZE/SIFT, affine/homography, optical flow and mesh methods as available. Show reference, overlap, outliers, confidence, difference/overlay preview and local distortion warnings.
- Merge inspector: radiance HDR, exposure fusion/Mertens, weighted/arithmetic mean, median, additive, min/max, sigma clipping, robust statistics, noise reduction, focus stacking, computational long exposure, super-resolution and custom weights. Explain math/domain/limitations; do not silently normalize or clip additive output. HDR controls include exposure normalization, response estimation, weighting, deghosting, reference selection and dynamic range.
- Panorama inspector: horizontal/vertical/multi-row/360/HDR groups, projection (cylindrical, spherical, equirectangular, rectilinear), camera/focal estimates, bundle adjustment, lens correction, exposure/WB matching, seams, multiband blending, parallax/ghost correction, crop and transparent boundaries. Provide manual placement, control points and seam editing.
- Global defaults → angle overrides → image overrides. Show inherited versus overridden values, reset scope, exclusion/replacement, reference, weights, masks, exposure, crop, noise and deghost controls. Reprocess one angle without invalidating unrelated work.
- Queue exposes per-stage/per-image progress, elapsed/estimated time, CPU/GPU where available, memory/temp storage, warnings and logs; prioritize, retry, cancel and resume. Unknown metrics are unavailable, not fabricated. Resource budgets and thermal limits trigger explicit recovery or user-approved compromises.

## 10. Editor and viewer (specification §§15–17)

Canvas-first editing with collapsible histogram, metadata and adjustment panels. Group controls into Light (exposure, contrast, highlights/shadows, whites/blacks), Color (WB, temperature/tint, saturation/vibrance, curves, levels, wheels, HSL), Detail (clarity, texture, dehaze, sharpening, luminance/chroma noise), Optics/Geometry (lens, crop, rotation, perspective, vignette) and Masks (local, gradient, brush). Provide presets, parameter copying, undo/redo and version history. Edits are recipes, not destructive source changes.

Color panel distinguishes scene-linear working space, preview transform and export profile. Offer supported Reinhard, Drago, Durand, filmic, ACES-inspired and local tone mapping; sRGB, P3, Adobe RGB, Rec.709/2020, ACEScg, ICC, HLG/PQ and LUT controls as applicable. Preview changes never modify underlying HDR.

Viewer supports fit/actual pixels, pinch/pan, exposure preview, HDR-aware display, histogram, focus/pixel/channel inspection, clipping, metadata, before/after, side-by-side and split comparison with synchronized zoom/pan. Compare originals, intermediate and final results; label proxy, color transform and output precision. Warn when display cannot reproduce the selected HDR gamut/range.

## 11. Media, files and projects (specification §§18–23)

Library offers grid/list/thumbnail/filmstrip, albums, collections/smart collections, favorites, ratings, tags, color labels, search and metadata filters. Use incremental local SQLite indexing, virtualized lists and cached thumbnails; show missing/relinked assets, RAW/HDR preview status and video playback.

Files provides folders, rename/copy/move/duplicate/delete, recycle/restore where feasible, multi-select, batch operations, search/filter/sort, drag/drop where supported, conflict resolution, checksums, duplicates and storage analysis. Distinguish managed assets from referenced assets and provider permissions. Support internal/external storage, SD/USB, photo libraries and native file providers where permitted. No broad permission requests without need. Destructive actions show affected sources and projects; never overwrite originals implicitly.

Metadata inspector shows EXIF/XMP/IPTC/GPS, camera/lens/exposure/time/orientation, bracket/codec/profile/bit depth and processing history. Support appropriate edits, XMP sidecars and batch operations; preserve original RAW and offer explicit privacy removal at export.

Projects maintain sources, sequences, bracket/angle groups, recipes, intermediates, outputs, notes, versions, history, dependencies and export settings. Provide duplicate/archive/restore/relocate/relink. Import wizard supports files/folders, camera roll, native pickers/share, external storage and archives; show grouping review and conflicts. Export wizard distinguishes scene-linear HDR, tone-mapped SDR, HDR display-referred, original RAW, high-bit-depth intermediates, web and archival outputs; show format, profile, resize/compression, naming, destination and metadata policy. Batch presets must validate before execution.

Recovery center shows autosave, interrupted jobs, incremental backups, archive verification, external backups and optional cloud sync/conflicts. Offline core remains usable. Cleanup previews reclaimable cache and protects originals, referenced assets and required recovery data.

## 12. Technical interaction contracts (specification §§1, 7, 24, 27, 30)

Flutter presentation → typed domain/use cases → project/catalog/storage services and processing queue → native camera adapters or C++17 versioned C ABI processing engine. Android Camera2/CameraX, MediaCodec/MediaMuxer, MediaStore/SAF and supported compute APIs; iOS AVFoundation/VideoToolbox/Core Media/Core Image/Metal/PhotoKit/Files. Select actual supported APIs, not speculative implementations. Preserve Python/Termux reference and OpenCV baseline per repository rules.

Capability snapshots, capture requests/results, asset identities, processing recipes, stage dependencies and job events are explicit contracts. UI does not own image buffers or infer successful capture from a button press. Use asynchronous operations, bounded workers, tiled/streaming processing, pyramids, storage-backed intermediates and cancellation. GPU acceleration is conditional on measured benefit. Persist recipes and source identity for reproducibility. Report errors with affected asset/stage, reason and recovery action.

## 13. Design acceptance and traceability (specification §§28–30)

These are target acceptance criteria, not verification results.

| Specification coverage | Design acceptance |
|---|---|
| §§1, 27, 29–30 | Audit first; preserve compatibility; document architecture, roadmap, progress, decisions and tests; no fake controls or silent fallback |
| §§2–7 | Capability-gated camera/video controls; validate combinations and recorded metadata on physical devices; overlays independent of output |
| §§8–14 | Handheld and unequal exposure datasets; independent stages and overrides; compare intermediates; preserve scene-linear and additive values |
| §§15–17 | Non-destructive recipes, correct preview/output distinction, synchronized comparison and accessible precise controls |
| §§18–23 | Verified file operations, relinking, metadata, import/export, archive and crash recovery; original protection |
| §§24–25 | Measured memory/resource behavior, bounded processing, cancellation and recovery; no silent resolution reduction |
| §§26, 28 | Phone/tablet layouts, keyboard/pointer where available, accessible labels, contrast, touch targets, reduced motion and real control behavior |

Test tripod and handheld brackets, moving subjects, low light, high contrast, unequal exposures, partial overlap, perspective changes, multiple RAW formats and large panoramas. Validate image quality objectively and visually; successful compilation is not proof. Use the repository audit to mark implemented/partial/missing/unverified and derive phased delivery; do not infer status from this design.

## 14. Visual-system refinements

Use existing slate/amber tokens consistently; channel colors distinguish angle groups, masks and telemetry, never as the sole status indicator. Reserve red for recording, clipping and destructive warnings with text/icons. Keep media canvas neutral and provide a neutral viewing surround when judging color. Use tabular numerals for exposure and progress. Maintain at least the existing 44px touch targets (logical pixels in Flutter), accessible contrast and visible focus; support reduced motion and screen-reader labels. The original desktop/tablet/mobile breakpoints are starting points; adapt to available constraints and orientation rather than device names.
