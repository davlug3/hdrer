# HDRer — UX Reference

Companion to SPECIFICATION.md. This document defines how the application behaves and looks to the user. SPECIFICATION.md defines what the application must do. If the two conflict, SPECIFICATION.md wins and this file is corrected.

Section references (e.g. "Spec §7") point to SPECIFICATION.md.

## 1. Principles

1. **Truthful controls.** A control that appears must work on this device. Unsupported capabilities are disabled with a reason, never hidden silently and never faked. (Spec §7, §37)
2. **No silent compromises.** Any action that would reduce quality (resolution, bit depth, format, color space, HDR to SDR) stops and asks, naming exactly what would change. (Spec §4, §11, §22, §24)
3. **Preview is not output.** Anything shown for convenience (tone-mapped preview, live merge preview, stretch, overlays) is labeled as a preview and never alters stored data. (Spec §6, §16, §31.5)
4. **Originals are untouchable.** The interface never offers an action that overwrites an original without an explicit, separately confirmed authorization. (Spec §21)
5. **Everything is re-runnable.** Every processing result shows which stage, settings, and inputs produced it, and can be rerun, skipped, or reverted. (Spec §14)
6. **Numbers over adjectives.** Show measured values (EV, ISO, SNR, residual in px, MB) next to any rating or description.
7. **Calm density.** Professional tools are dense, but every element earns its place. No decorative elements, no redundant labels, no controls without a function. (Spec §26)
8. **One-handed capture, two-handed craft.** Camera screen is operable one-handed in portrait. Editing and processing screens may assume two hands or a tablet.
9. **Recoverable by default.** Every destructive action is undoable, goes to the recycle bin, or requires typed or held confirmation.
10. **Work survives interruption.** Calls, backgrounding, low battery, thermal throttling, and crashes never lose captured frames or settings. (Spec §23)

## 2. Information Architecture

### 2.1 Top-level destinations (Spec §26)

| Destination | Purpose | Primary object |
|---|---|---|
| Camera | Capture photo, video, bracket, panorama, stack | Capture session |
| Library | Browse and curate indexed media | Media item |
| Files | Browse storage locations, manage files | File or folder |
| Projects | Group sources, settings, results | Project |
| Processing | Run and inspect pipeline stages | Stage / job |
| Editor | Non-destructive development | Edit version |
| Task Queue | Monitor and control background work | Job |
| Settings | Preferences, capabilities, storage, backups | Setting |

### 2.2 Navigation model

- **Phone portrait:** bottom navigation bar with Camera, Library, Projects, Queue, and a "More" destination containing Files, Processing, Editor, Settings. Processing and Editor are also entered contextually from a project or an image, and not only from "More".
- **Phone landscape:** Camera uses a full-bleed layout. Other destinations use a navigation rail.
- **Tablet and foldable (width ≥ 600 dp):** persistent navigation rail with all eight destinations. Library, Projects, and Processing use list-detail layouts. Editor uses canvas plus side panels.
- Camera is the launch destination unless the user changes it in Settings.
- Back navigation returns to the previous context, never silently discards unsaved parameter edits (see §11.4).

### 2.3 Object model visible to the user

```
Project
├── Sources (referenced or managed originals)
├── Groups
│   ├── Exposure bracket groups
│   └── Panorama angle groups (each contains bracket groups)
├── Pipeline (stages and per-stage settings, with overrides)
├── Results (intermediate and final)
├── Edit versions (virtual copies, snapshots)
├── Exports (presets and history)
└── History (processing and version log)
```

The interface uses these exact nouns everywhere: **Project, Group, Angle, Frame, Stage, Result, Version, Export**. Do not introduce synonyms.

## 3. Modes

### 3.1 Basic and Advanced (Spec §26)

| Aspect | Basic | Advanced |
|---|---|---|
| Camera | Mode picker, exposure compensation, tap-to-focus, shutter | Full manual control strip, monitoring overlays, locks, bracket and sequence builder |
| Processing | One "Process" action using automatic settings, with a summary of choices made | Stage-by-stage control, algorithm selection, per-angle and per-image overrides |
| Editor | Essential sliders (exposure, contrast, highlights, shadows, white balance, saturation), crop, presets | Full tool set including curves, HSL, masks, lens, healing |
| Export | Presets only | Format, bit depth, color space, transfer function, metadata, naming |
| Diagnostics | Plain-language messages | Plain-language message plus technical details |

Rules:
- Switching mode never changes stored settings or results. It only changes what is shown.
- If a setting made in Advanced affects a result and the user returns to Basic, Basic shows a "Custom settings applied" indicator with a link to view them.
- Basic mode still obeys all "no silent compromise" rules.

## 4. Visual Design Foundations

### 4.1 Color

- The default theme is dark, with **neutral gray** surfaces (no tint). Surfaces around an image must not introduce a color cast that biases judgment. Provide a light theme that follows the same neutral rule.
- Photographic content areas (viewer, editor canvas, compare view) use a user-selectable neutral background: black, 18% gray, or mid-gray.
- Accent color is used sparingly for the active state and primary action. Default accent is a single hue, desaturated.
- Semantic colors, consistent in every screen:
  - **Info:** neutral or accent
  - **Warning:** amber (potential quality impact, unverified capability)
  - **Error:** red (failed or blocked)
  - **Success:** green (verified, completed)
  - **Preview/Derived:** a distinct, consistent badge style (see §12)
- Clipping indicators use fixed colors: highlight clipping red, shadow clipping blue. These must be configurable and accessible (see §14).
- Do not use color alone to convey state. Pair with icon or text.

### 4.2 Typography

- System font. Numeric values use tabular figures so values do not jitter while scrubbing.
- Minimum body size 14 sp. Monitoring overlay labels may be 11 sp but must meet contrast requirements (§14).
- Units are always shown: EV, ISO, s, mm, K, px, MB, %, dB.

### 4.3 Spacing and sizing

- 4 dp base grid. Touch targets at least 48 × 48 dp. Camera controls used while shooting at least 56 × 56 dp.
- Sliders have a visible numeric value, tap-to-type, and a reset affordance (double-tap or reset icon).
- Icons are paired with text labels in Advanced mode where space allows. Icon-only controls require a tooltip or long-press label.

### 4.4 Motion

- Motion communicates state change only. Standard durations 150-250 ms.
- Respect the system reduce-motion setting. With reduce-motion on, replace transitions with cross-fades or instant changes.
- No animation may run on the camera preview path in a way that costs frame rate.

## 5. Camera

### 5.1 Layout (phone portrait)

```
┌────────────────────────────────────┐
│ status: battery · storage · temp · │  Status strip
│ remaining time · format · mode     │
├────────────────────────────────────┤
│                                    │
│          LIVE PREVIEW              │  Preview + overlays
│   (overlays, tap-to-focus, zoom)   │
│                                    │
├────────────────────────────────────┤
│ [ISO][SS][EV][F][WB][AF] ...       │  Parameter strip (Advanced)
│ adjustment dial / value entry      │
├────────────────────────────────────┤
│ mode picker                        │
│ [gallery]   ( SHUTTER )   [lens]   │  Primary controls
└────────────────────────────────────┘
```

- Landscape: parameter controls move to the side adjacent to the thumb, preview is full-bleed, status strip overlays at the edge.
- The shutter button is always reachable and never hidden by overlays.

### 5.2 Mode picker (Spec §3)

Modes are grouped to avoid a long flat list:

- **Still:** Single, Burst, Continuous
- **Bracket:** Exposure, Focus, ISO, White balance, Custom sequence
- **Merge:** HDR, Exposure fusion, Focus stack, Multi-frame NR, Long exposure, Light trail, Super-resolution
- **Panorama:** Panorama, HDR panorama
- **Time:** Interval, Time-lapse
- **Video**

Each mode shows a one-line description on first selection and a "?" with the mathematical or practical summary. Modes that the device cannot support are shown disabled with the reason (e.g. "Needs RAW capture. This camera does not expose RAW.").

### 5.3 Parameter strip (Spec §2)

Each parameter (ISO, shutter, EV, aperture, focus, WB, metering, zoom, stabilization, flash/torch) is a chip showing:

- Current value (live)
- **A / M** state (auto or manual), toggled by tapping the label
- A lock icon where applicable (AE, AF, AWB)

Interaction:

- Tap chip: opens the adjustment control for that parameter (dial or slider) with configurable increment, plus a "type value" action and a "reset to auto" action.
- Long-press chip: opens presets and increment settings for that parameter.
- Parameters operate independently in auto or manual wherever hardware permits. Where hardware couples parameters (e.g. shutter and ISO priority), the UI shows the coupling and which parameter is currently derived.
- Values are shown as **requested** and **actual** when they differ (e.g. requested 1/120 s, actual 1/125 s). Actual values come from capture result metadata.

### 5.4 Capability-driven states (Spec §7)

Every control has exactly one of these states:

| State | Appearance | Behavior |
|---|---|---|
| Available | Normal | Works |
| Limited | Normal plus info icon | Works within a reduced range. Tapping shows the limits |
| Unsupported | Disabled, with reason line | Tapping shows why and, if applicable, what would enable it (e.g. "Select the main camera") |
| Unverified | Normal plus amber dot | Present in API, not yet validated on this device model. Tapping shows status |

Never silently substitute another value. If a requested configuration is invalid, show the conflict and the nearest valid options for the user to choose.

### 5.5 Configuration validation (Spec §5)

For video and for sequences, validation is on the **whole configuration**:

- The settings panel shows a validity indicator at the top.
- When one setting makes another invalid, the dependent setting is flagged immediately with the reason and a list of compatible values.
- "Apply" is disabled while the configuration is invalid, and the blocking conflicts are listed.

### 5.6 Monitoring overlays (Spec §6)

- Overlays are toggled from an overlay panel. Each has a visible on/off state and a settings entry.
- Overlay panel groups: **Exposure** (histograms, waveform, parade, vectorscope, false color, zebra, clipping), **Focus** (peaking, magnification), **Composition** (grids, frame guides, safe areas, level, horizon), **Color** (preview LUT), **Status** (audio meters, remaining time, battery, storage, thermal).
- Each overlay can be positioned and resized where it is a panel (scopes). Presets can be saved.
- A persistent **"Overlays not recorded"** indicator is shown when overlays are active. If the user enables embedding, a prominent **"Overlays burned in"** indicator replaces it.
- Scopes state the color space, transfer function, and range they are interpreting (e.g. "Rec.709 · Limited"). Changing the capture profile updates this label.
- Preview LUT is labeled **Preview LUT** and shows whether it is applied to preview only.

### 5.7 Focus and exposure interaction

- Tap: set focus and exposure point. Long-press: lock AE/AF with a visible lock badge.
- Drag on the focus point: adjust exposure compensation.
- Pinch: zoom. The zoom control shows optical versus digital segments distinctly and shows the active physical camera.
- Manual focus uses a distance scale with magnification and peaking available inline.

### 5.8 Sequence builder (Spec §3)

- Visual list of steps (each step: parameters, count, delay). Preview of total frames, estimated duration, estimated storage, and estimated memory/thermal load.
- Validation per step and for the whole sequence (§5.5).
- Save and load sequences as named presets.
- During capture: a progress strip shows step N of M, frame N of total, and per-frame actual values as they complete.

### 5.9 Capture feedback and safety

- Shutter feedback: haptic plus visual flash on the thumbnail, with the thumbnail showing as "saving" until written.
- If storage is below the estimated need for the current mode, block with a clear message before capture starts, with options (change destination, reduce frame count, free space).
- Thermal state is shown with escalating indicators. If the device throttles, show what changed (e.g. "Frame rate limited to 30 fps by device") rather than silently adapting.

### 5.10 Panorama capture (Spec §12, §31.2)

- Full-screen guide: grid of target cells based on lens FOV and overlap, with the current cell highlighted.
- Live indicators: roll, drift, speed, and parallax warning.
- Row and layout selector before capture, with a preview of the planned coverage.
- Per-shot confirmation tick on captured cells. Tap a cell to retake.
- After capture, a summary shows coverage, gaps, and a "Continue to project" action.

### 5.11 Time-lapse and intervals (Spec §31.1)

- Setup shows interval, count or duration, ramp, and a computed result: output clip length at selected playback fps, estimated storage, estimated battery.
- During capture: a minimal screen-dimmed state with frame count, time remaining, last-frame thumbnail, and an obvious stop control.
- A running log of exposure changes per frame is available.

## 6. Library

### 6.1 Views (Spec §19)

- Grid (default), list, filmstrip, and large thumbnail. View choice persists per collection.
- Grid supports pinch to change thumbnail size, in discrete steps.
- Lists are virtualized and must scroll without dropped frames on the target device class (§15).

### 6.2 Item badges

Each item can show, optionally, small badges for: RAW, HDR, merged result, panorama, video, favorite, rating, color label, "source missing", "has edits", "in project".

### 6.3 Search and filter

- Single search field with structured filter chips (type, date, camera, lens, ISO range, exposure range, rating, tag, color label, project, format).
- Smart collections are saved filters and show their rule on open.
- Active filters are always visible as chips, and "Clear all" is one tap.

### 6.4 Selection

- Long-press to enter selection mode. Drag across to range-select.
- Selection toolbar shows the count and relevant actions: Add to project, Group as bracket, Rate, Tag, Label, Export, Share, Move to collection, Delete.
- "Group as bracket" and "Group as angle" show the detected exposure spread before confirming.

### 6.5 Missing and relocated files (Spec §19, §21)

- Missing sources are shown with a distinct placeholder (not an error icon on a blank).
- Tapping offers: Locate file, Relink folder, Remove from catalog. Relink matches by checksum and metadata and shows the candidates found.

## 7. Files

- Breadcrumb navigation, storage locations as top-level roots (Internal, SD card, USB, Providers, Photo library), shown only where permitted.
- Operations: create, rename, copy, move, duplicate, delete, multi-select, batch. Copy and move show conflict resolution (skip, replace, keep both, apply to all) with side-by-side details (size, date, checksum).
- Delete goes to the recycle bin where feasible. Where not feasible, the dialog states plainly that deletion is permanent.
- Checksum verification: available per item and for batches, with a result list.
- Duplicate detection: groups with a clear keep/remove selector. Nothing is removed without explicit confirmation.
- Storage analysis: visual breakdown by type, project, and cache, with "Clear cache" actions that state what will be deleted and what will be recomputed.
- Permission requests are made at the point of need with an explanation. Denied permissions produce an actionable empty state, not a blank screen.

## 8. Projects

### 8.1 Project list

- Cards show name, thumbnail, status (empty, ready, processing, needs attention, complete), last modified, size on disk, and storage mode (managed or referenced).
- Sorting by modified, name, size, and status.

### 8.2 Project detail

Tabs: **Overview**, **Sources**, **Groups**, **Pipeline**, **Results**, **Versions**, **Exports**, **Notes**, **History**.

- **Overview:** thumbnail of latest result, stage status summary, quick actions (Process, Edit, Export), warnings.
- **Sources:** all frames with managed/referenced status, checksums, missing-file indicators.
- **Groups:** bracket groups and angles with their detected parameters and an editor to reassign frames (§9.2).
- **Pipeline:** stage list (§9.1).
- **Results:** every intermediate and final output, each labeled with its producing stage and settings hash.
- **Versions / History:** linear history with restore points.

### 8.3 Project operations (Spec §21)

Duplicate, Archive, Restore, Relocate, Relink sources. Each shows a plan before executing (what will be copied or moved, size, destination) and a result summary afterwards.

## 9. Processing

### 9.1 Pipeline view (Spec §14)

A vertical list of the 13 stages. Each stage row shows:

- Name and status: **Not run**, **Queued**, **Running**, **Complete**, **Stale** (inputs or settings changed), **Skipped**, **Failed**, **Canceled**
- Last run time and duration
- Settings summary (one line)
- Actions: Run, Rerun, Skip, Cancel, Resume (as applicable), Open settings, View result

Rules:

- **Stale** is shown on downstream stages when upstream settings change. The user sees exactly which stages will be recomputed before choosing "Run affected".
- Stages that do not apply to the current project type (e.g. Panorama registration for a single bracket) are shown collapsed, not omitted, with "Not applicable" and the reason.
- A stage with unmet dependencies shows what is missing, with a link.
- Skipped stages state the consequence ("Alignment skipped. Frames will be merged unaligned.").

### 9.2 Group and angle management (Spec §13)

- Angles shown as a grid or list; each contains bracket groups with thumbnails of frames sorted by exposure.
- Per frame: include/exclude toggle, reference-frame star, manual weight, exposure correction, replace.
- Settings inheritance is explicit: every setting shows its origin as **Global**, **Angle**, or **Image**. An overridden value shows an override marker and a "Revert to inherited" action.
- A "Compare settings" view shows differences between two angles or images.
- "Reprocess this angle" runs only the stages needed for that angle and shows the affected downstream stages.

### 9.3 Algorithm selection (Spec §9, §10)

- Each method is shown with: name, one-line summary, domain (**scene-linear** or **display-referred**), when to use it, known limitations, and its parameters.
- "Automatic" selection is a selectable option, and its decision is shown after the run with the reasons (e.g. "Chose AKAZE + homography: low feature count with ORB, small perspective change").
- A tooltip or detail sheet gives the mathematical behavior in plain language, with an expandable formula.
- Additive, maximum, minimum, and other non-averaging methods display a persistent notice: "Result is not normalized or tone-mapped." (Spec §10)

### 9.4 Review of results

- After a stage completes, show a compact result card: output preview (labeled), measured metrics (alignment residual, inlier ratio, rejected pixels, SNR gain, dynamic range), warnings, and "Compare with input".
- Quality problems are flagged with specific causes and options (e.g. "3 frames excluded by alignment (residual > 2.0 px). Review frames / Change threshold / Continue").
- Deghost maps, weight maps, and rejection maps are available as overlays on the result.

### 9.5 Pre-run summary and compromise prompts

Before long runs, show: stages to run, estimated time, memory and temp storage needs, and output size. If memory limits would force a quality trade-off (Spec §24), show a modal:

```
Not enough memory to process at full resolution in one pass.

Options
 • Process in tiles (slower, full quality)   ← recommended
 • Free memory by closing background jobs
 • Reduce resolution to 50% (lower quality)

[Cancel]
```

Resolution reduction is never the default and never applied without the user selecting it.

## 10. Image Viewer (Spec §17)

### 10.1 Layout

- Full-screen canvas. Chrome (top bar, bottom bar) auto-hides on tap and restores on tap.
- Top bar: back, file name or result label, info, overflow. Bottom bar: compare, histogram, channels, clipping, exposure preview, edit.

### 10.2 Interaction

- Pinch zoom, double-tap to toggle fit and 100%, pan, two-finger rotate disabled by default.
- **100% view** means one image pixel per device pixel, and is labeled "100%" with the actual scale shown during zoom.
- Pixel inspector: long-press shows a loupe with coordinates and values in the chosen space (scene-linear float, working space, output space), with RGB and luminance.
- Channel view: R, G, B, luminance, alpha. Clipping overlays toggle independently for highlights and shadows, with configurable thresholds.
- Metadata sheet: grouped (Capture, Camera/Lens, Color, Processing history, Raw EXIF/XMP/IPTC) with copy and search.

### 10.3 HDR-aware display

- If the display supports HDR, show a badge indicating **HDR display active** and the headroom in stops.
- If the display does not support HDR, show an **SDR preview** badge. The underlying data is unchanged.
- Exposure preview adjustment is labeled **Preview exposure** and has a reset. It never modifies the source or the result. Exporting from the viewer ignores it unless the user explicitly applies it.

### 10.4 Compare (Spec §17)

- Modes: split (draggable divider), side-by-side, before/after toggle, and A/B flip.
- Synchronized zoom and pan is on by default with a lock icon to unlink.
- Any two items can be compared: original frames, intermediate results, final outputs, edit versions.
- Each pane is labeled with its identity (stage, version) and, if relevant, its color space and whether it is previewed.

## 11. Editor

### 11.1 Layout

- **Phone:** canvas on top. Tool tabs along the bottom open a panel that occupies the lower portion. Panel can be collapsed to view the full canvas.
- **Tablet:** canvas center, tool panel on the right, history/versions on the left (collapsible).
- Canvas supports all viewer interactions (§10.2) plus mask editing.

### 11.2 Tool groups (Spec §15)

| Group | Tools |
|---|---|
| Basic | Exposure, Contrast, Highlights, Shadows, Whites, Blacks, White balance (temperature, tint), Saturation, Vibrance |
| Tone | RGB curves, Levels, Tone mapping method and parameters |
| Color | Color wheels, HSL, Camera profile, LUT |
| Detail | Sharpening, Luminance NR, Chrominance NR, Local contrast, Clarity, Texture, Dehaze |
| Geometry | Crop, Rotate, Perspective, Upright, Lens correction, Vignette |
| Local | Brush, Gradient, Subject/Sky/Person masks, Healing/Clone |
| Effects | Film emulation, Grain, Halation |

### 11.3 Control behavior

- Every slider: numeric display, tap to type, double-tap reset, long-press to see the default and the range, and fine-adjust gesture.
- Group-level and tool-level "Reset" with confirmation only when more than one control would change.
- Each modified control shows a modified marker. A "Modified only" filter lists changed controls.
- Slider ranges for scene-linear sources reflect actual headroom, not an SDR clamp. Exposure and highlight recovery controls show when they operate beyond SDR range.

### 11.4 Undo, history, and versions (Spec §15)

- Undo and redo are always visible. Gesture shortcuts are optional.
- History panel lists named steps with timestamps, and tapping previews that state. Restoring creates a new history entry, not a deletion.
- **Versions** (virtual copies) and **Snapshots** are distinct: versions are parallel edits, snapshots are named restore points within a version.
- Leaving the editor never discards edits. Edits autosave and the screen shows "Saved" state subtly.

### 11.5 Masks

- Mask list with name, type, visibility toggle, invert, feather, density.
- Boolean operations (add, subtract, intersect) available between masks.
- Overlay display options: red overlay, grayscale, and mask-only. Overlay is preview-only.
- ML-generated masks are tagged with the model name and version and are always editable with brush.

### 11.6 Copy and paste settings

- "Copy settings" opens a checklist of tool groups to include. "Paste" shows what will be overwritten.
- Presets show the tools they affect and apply additively by default.

### 11.7 Tone mapping and color (Spec §16)

- A persistent, visible **color pipeline readout** shows: Working space, Display (preview) transform, Output space. Each is tappable to change where allowed.
- Changing the tone mapping method shows the algorithm's parameters and a plain-language description.
- The tone mapping control is labeled to indicate it affects **output and preview rendering**, not the stored HDR data.

## 12. Labels and Badges

These labels are used consistently. Do not rename.

| Label | Meaning | Shown when |
|---|---|---|
| **Preview** | A low-resolution or transformed view for convenience | Live merge preview, tone-mapped view, stretch, preview exposure |
| **Derived** | Produced by a pipeline stage, not captured | Any intermediate or final result |
| **Original** | Source file as captured or imported | Source frames |
| **Scene-linear** | Linear radiance, unclipped, working data | HDR and stack results |
| **Display-referred** | Tone-mapped or encoded for display | SDR outputs |
| **Stale** | Result no longer matches current inputs or settings | Downstream stages |
| **Unverified** | Capability not validated on this device model | Capability states |
| **ML** | Produced by a machine learning model | ML masks, denoise, super-resolution |
| **Overlays not recorded / burned in** | Whether monitoring overlays are in the file | Camera |

## 13. Task Queue (Spec §25)

### 13.1 List

Each job card shows: title (project and operation), current stage, overall progress, per-image progress (expandable), elapsed time, estimated remaining time, priority, and status.

States: Queued, Running, Paused, Completed, Failed, Canceled, Resumable.

### 13.2 Details

- Resource panel: CPU and GPU usage (where available), memory, temp storage, thermal state.
- Log panel: timestamped, filterable by level (info, warning, error), with copy and export.
- Warnings and errors list the affected frame, stage, and recommended action.

### 13.3 Controls

- Cancel (with confirmation if the job is more than N minutes in), Retry, Retry from failed stage, Resume, Prioritize (move to front), Pause where supported.
- Canceling keeps completed intermediate results and states so.
- A persistent mini progress indicator appears on every screen when jobs are running, tapping to open the queue.
- System notifications report completion, failure, and jobs waiting for user input. They never contain image previews of private content unless the user enables that.

### 13.4 Interruption recovery (Spec §23)

On relaunch after a crash or kill, show a **Recovery** prompt listing interrupted jobs and unsaved sessions with "Resume", "Review", and "Discard" for each. Discard requires confirmation and says what will be lost.

## 14. Accessibility

- All functionality is reachable with TalkBack and VoiceOver. Every control has a meaningful label, role, and value. Sliders announce value, unit, and range.
- Scopes and overlays expose a text summary on demand (e.g. "Highlights clipped: 2.3% of pixels").
- Contrast: text at least 4.5:1, essential icons and overlay labels at least 3:1, measured against both dark and light themes and over the camera preview (use outline or scrim where needed).
- Clipping, focus peaking, zebra, and false color have configurable colors, with at least one color-blind-safe preset each.
- Support system font scaling up to 200% on non-camera screens. On the camera screen, critical controls scale to a defined maximum and the layout remains operable.
- Do not rely on gestures alone. Every gesture has a visible alternative.
- Haptics are optional and can be disabled.
- Localization-ready: no concatenated strings, units and numbers formatted by locale, layouts tolerate longer text.

## 15. Performance Targets for UX

Targets assume a defined reference device class (record the exact devices in TESTING.md). Treat these as acceptance thresholds to be measured, not assumptions.

| Interaction | Target |
|---|---|
| Camera preview | Sustained at the selected frame rate with overlays on, within thermal limits |
| Parameter change to preview reflect | As fast as the hardware reports it. UI acknowledges within 100 ms |
| Overlay update (histogram, waveform, zebra, peaking) | At least 15 updates per second, with no preview frame drops |
| Library scrolling | 60 fps on virtualized lists with cached thumbnails |
| Open image in viewer | First visible frame within 300 ms from cached preview, then progressive refinement |
| Editor slider interaction | Preview updates within 100 ms at preview resolution, refines at full resolution after release |
| Cold start to camera ready | Documented per device, regression-tracked |
| UI thread | No operation longer than 16 ms in interaction paths. Long work runs in isolates or native workers |

Progressive rendering rule: show a lower-resolution result immediately, then refine, and label refinement-in-progress with a subtle indicator.

## 16. Messages, Errors, and Empty States

### 16.1 Message structure

Every warning or error has:

1. **What happened** (plain language, specific)
2. **Why** (cause, if known)
3. **What you can do** (actions, in order of recommendation)
4. **Details** (expandable technical information: error code, stage, frame, engine version, log link)

Example:

```
Alignment failed for 2 of 7 frames.
Too few matching features in frames 4 and 6 (low contrast, motion blur).

[Try ECC registration]  [Exclude these frames]  [Open frames]
Details ▾  code ALN-0x12 · stage Alignment · engine 1.4.0
```

### 16.2 Rules

- No generic messages ("Something went wrong").
- No blame language. No exclamation marks.
- Do not truncate data-loss warnings. State what would be lost and whether it is recoverable.
- Confirmation dialogs use verb-specific button labels ("Delete 12 items", not "OK").
- Permanent deletion of user data requires an additional confirmation step proportional to impact (for example typing the project name for project deletion).

### 16.3 Empty states

Each major screen has an empty state that states what belongs there and offers the first action (e.g. Library: "No media indexed yet. Import files or capture." with Import and Capture actions). Permission-denied states explain what access is needed and offer to open system settings.

## 17. Settings

Sections:

- **General:** theme, startup screen, units, language, mode default.
- **Camera:** default format, default overlays, increments, grids, shutter feedback, location tagging.
- **Capabilities:** read-only registry per camera (Spec §7), verification status, export report.
- **Processing:** memory budget, worker count, thermal policy, temp storage location, default algorithms.
- **Color:** working space, display transform, preview background, ICC and LUT management.
- **Storage:** managed library location, cache sizes, recycle bin retention, storage analysis.
- **Backup:** automatic backup schedule, destinations, verification, restore.
- **Privacy:** metadata scrub defaults, location handling, C2PA identity, notification content.
- **Advanced:** logging level, diagnostics export, experimental features (each labeled).
- **About:** versions (app, engine, ABI), licenses, build info.

Rules:

- Each setting states its effect, and states clearly when it requires a restart or affects existing projects.
- Memory budget and thermal policy settings show their quality implications (what is slower, what is refused) rather than only a number.
- Experimental features are off by default, labeled **Experimental**, and never required for core workflows.

## 18. Export

- Export sheet is organized as: **Destination**, **Format**, **Quality and size**, **Color**, **Metadata**, **Naming**.
- A **Summary** pane states the final result in words and numbers (format, bit depth, color space, transfer function, dimensions, estimated size, metadata) before the action button.
- Separate presets for the targets in Spec §22: Scene-linear HDR, Tone-mapped SDR, HDR display-referred, Original RAW, High-bit-depth intermediate, Web-ready, Archival.
- If the chosen container or encoder is unavailable on the device, the format is disabled with the reason. The UI never substitutes another format.
- If a setting would reduce quality relative to the source (e.g. 32-bit float to 8-bit), the summary shows a **Quality reduction** line naming the specific change.
- Batch export shows a per-item plan and reports success, warnings, and failures afterwards with "Retry failed".
- Export history lists past exports with their settings, destination, and checksum.

## 19. Onboarding and Help

- First run: minimal, skippable. Choose mode (Basic or Advanced), grant only the permissions needed for the first action, and run a capability scan with a visible result summary.
- Contextual help: a "?" on complex controls opens a short explanation with an example. Help content is available offline.
- Glossary for technical terms (scene-linear, EV, dynamic range, deghosting, etc.).
- No marketing screens, no mandatory tours, no account requirement. Cloud features are opt-in and never gate core functions.

## 20. Component Inventory

Reusable components, each with defined states (default, pressed, disabled, focused, error) and accessibility semantics. Implement once and reuse.

- Parameter chip (value, A/M state, lock)
- Precision slider and dial (numeric entry, reset, increments)
- Capability-state wrapper (available, limited, unsupported, unverified)
- Badge (Preview, Derived, Scene-linear, ML, Stale, etc.)
- Stage row (status, actions, summary)
- Settings-origin marker (Global, Angle, Image)
- Result card (preview, metrics, warnings)
- Job card (progress, resources, logs)
- Compare view (split, side-by-side, flip, synchronized)
- Scope panel (histogram, waveform, parade, vectorscope)
- Mask list item
- Message block (what / why / action / details)
- Confirmation dialog (verb-labeled)
- Compromise dialog (options with quality labels)
- Empty-state block

## 21. Screen Checklist (Acceptance)

A screen is not complete until all items are verified. Record results in TESTING.md.

- [ ] Every control has a function. No inert or placeholder controls.
- [ ] Every control maps to a capability state where hardware-dependent.
- [ ] Unsupported controls are disabled with a reason, never hidden or faked.
- [ ] Preview-only visuals are labeled and do not alter stored data.
- [ ] No action silently reduces quality. Compromises are shown and chosen by the user.
- [ ] Units shown on all numeric values.
- [ ] Phone portrait, phone landscape, and tablet layouts are verified.
- [ ] Basic and Advanced modes verified, and mode switching changes no stored data.
- [ ] Empty, loading, error, and permission-denied states implemented.
- [ ] Destructive actions are undoable, recoverable, or explicitly confirmed.
- [ ] Screen reader pass completed (labels, roles, values, order).
- [ ] Contrast, font scaling, and reduce-motion verified.
- [ ] Performance targets in §15 measured on the reference devices.
- [ ] Interrupted-state behavior verified (backgrounding, rotation, low battery, kill and relaunch).
- [ ] All user-facing strings externalized for localization.
- [ ] [D] Device-dependent behavior verified on physical Android and iOS devices, with device and OS recorded.

## 22. Open Questions

Track unresolved UX decisions here and record the outcome in DECISIONS.md.

- Reference device classes for performance targets
- Exact accent color and theme tokens
- Whether Processing is a top-level destination on phones or reached only from Projects
- Default overlay set for Basic mode
- Watch remote scope for the first release
