# HDRer — UI Reference

Companion to SPECIFICATION.md, UX.md, and DESIGN.md.

- SPECIFICATION.md defines what the application does.
- UX.md defines how it behaves.
- DESIGN.md defines the visual identity and all tokens (color, type, spacing, motion).
- **UI.md defines components, screen layouts, and Flutter rendering rules**, using the tokens in DESIGN.md.

If documents conflict, SPECIFICATION.md wins, then UX.md, then DESIGN.md, then this file. Values marked **(proposed)** are starting values to be confirmed on reference devices and recorded in DECISIONS.md.

Tags: **[H]** verifiable on a desktop host (golden tests, widget tests). **[D]** requires physical-device validation.

## 1. Principles

1. **The image is the interface.** Chrome recedes. Surfaces around images are neutral so they do not bias color judgment.
2. **Tokens, not literals.** No color, size, radius, duration, or text style is written inline in a widget. Everything comes from the token layer (DESIGN.md).
3. **One component per job.** A control exists once in the component library (§5) and is reused. No screen-local variants.
4. **Heavy pixels never touch the Dart UI thread.** Camera preview, scopes, overlays, and image tiles are produced natively or by the engine and displayed by Flutter (§9).
5. **Every state is designed.** Default, pressed, focused, disabled, loading, error, and empty states exist for each component (§5.0).
6. **Adaptive by construction.** Layouts are driven by window size classes, not device names (§4).

## 2. Design Tokens

Tokens are defined in **DESIGN.md**, which is the single source of truth for visual identity. UI.md consumes them and never redefines them.

| Need | See |
|---|---|
| Color roles, surface families (chrome and neutral), accent and status, identity colors, text colors, light theme | DESIGN.md §2, §3 |
| Critical viewing screens and neutral image fields | DESIGN.md §3 |
| Canvas background options | DESIGN.md §3.4 |
| Typography (Inter, JetBrains Mono, scale) | DESIGN.md §4 |
| Spacing, radii, sizing, touch targets, elevation | DESIGN.md §5 |
| Monitoring overlay colors | DESIGN.md §6 |
| Badge colors | DESIGN.md §7 |
| Interaction states | DESIGN.md §8 |
| Motion | DESIGN.md §9 |
| Window classes, panel and sheet behavior | DESIGN.md §10 |
| Dart token delivery (`HdrerTokens`, `SurfaceScope`) | DESIGN.md §10.3 |
| Contrast, luminance-match, and color-vision checks | DESIGN.md §11 |

Rules for this document:

- Components read **roles** (`surface.panel`, `text.secondary`, `accent.primary`, `status.warning`), never hex values.
- Where this document says `warning`, `error`, or `accent`, it means `status.warning`, `status.danger`, and `accent.primary` in DESIGN.md.
- Token lint (DESIGN.md §11.2) applies to every component in this file.

## 3. Iconography

- Base set: Material Symbols (outlined), weight 400, optical size 24. Use filled variants for the active state only.
- **Custom glyphs required** (no stock equivalent is adequate): histogram, waveform, RGB parade, vectorscope, false color, zebra, focus peaking, exposure bracket, focus bracket, HDR merge, exposure fusion, focus stack, panorama row/column, 360 sphere, interval/time-lapse ramp, AE lock, AF lock, AWB lock, gain map, scene-linear, tone map, deghost, alignment, mesh warp, upright, stage states (not run, running, stale, skipped).
- Custom icons are authored as SVG on a 24 dp grid with a 2 dp live area padding and 1.5 dp stroke, converted to an icon font or `vector_graphics` assets, and listed in a gallery screen.
- Every icon-only control has a semantic label and tooltip (UX §4.3).

## 4. Layout System

### 4.1 Window size classes

| Class | Width | Typical device | Navigation | Panes |
|---|---|---|---|---|
| Compact | < 600 dp | Phone portrait | Bottom bar | 1 |
| Medium | 600-839 dp | Large phone landscape, small tablet, folded | Rail | 1-2 |
| Expanded | ≥ 840 dp | Tablet, unfolded foldable | Rail (extended optional) | 2-3 |

Height classes (compact < 480 dp) are checked too, since phone landscape is compact in height.

Implementation: a single `AdaptiveScaffold`-style wrapper reads `MediaQuery.sizeOf` and exposes `WindowClass`. Screens do not query raw pixel widths.

### 4.2 Pane patterns

- **Single pane:** compact.
- **List-detail:** Library, Projects, Processing, Task Queue on medium and expanded.
- **Canvas + side panel:** Editor and Viewer on medium and expanded. Panel width 320-400 dp.
- **Canvas + two panels:** Editor on expanded (history/versions left 280 dp, tools right 360 dp).
- Foldables: respect hinge/fold areas (`DisplayFeature`). Never place controls across a fold. Tabletop posture may be used for camera preview over controls where supported [D].

### 4.3 Safe areas and system UI

- Camera: edge-to-edge, with controls inside safe insets and display cutouts.
- Gesture navigation insets are respected. Bottom controls sit above the gesture bar.
- Status bar and navigation bar icon brightness follow the active surface under them.

## 5. Component Library

Each component defines: anatomy, dimensions, states, and semantics. All components live in `hdrer_design/components` and appear in a **component gallery** screen (debug builds) using Widgetbook or an equivalent [H].

### 5.0 Shared states

Every interactive component implements: `default`, `hovered` (pointer), `pressed`, `focused` (2 dp `accent.primary` ring, offset 2 dp), `disabled`, `loading`, `error`. Disabled components keep their layout, use `text.disabled`, and expose a **reason** string through semantics and a tooltip or sheet (UX §5.4).

### 5.1 Parameter chip

```
┌────────────┐
│ ISO   A    │   label (label style) + A/M indicator
│ 400        │   value (value style, tabular)
└────────────┘
```

- Size: min 72 × 56 dp. Radius `md`. Fill `surface.panel`; active (adjusting) fill `surface.hover` with `accent.primary` outline.
- A/M indicator: `A` in `text.secondary`, `M` in `accent.primary`. Tap target covers the whole chip; A/M toggle is the label area with a 48 dp hit region.
- Lock badge (AE/AF/AWB): 16 dp icon at the top-right in `accent.primary`.
- When requested ≠ actual, show actual as the value and requested as a secondary line in `text.secondary` (UX §5.3).
- Capability states (UX §5.4): *Limited* adds an info glyph; *Unsupported* uses disabled style and reason; *Unverified* adds a 6 dp `status.warning` dot.

### 5.2 Precision dial and slider

- **Dial** (camera): horizontal ruler with tick marks, center indicator, haptic detent per increment, visible numeric readout (`value-lg`), increment selector, type-value button, reset-to-auto button. Height 88 dp.
- **Slider** (editor): track 6 dp, thumb 20 dp visual / 48 dp hit area on compact and medium (4 dp track and 12 dp thumb on expanded, DESIGN.md §12), numeric field at right (`value`, tap to type), reset icon at left appears only when value ≠ default. Center-origin sliders (exposure, tint) draw the fill from the origin.
- Fine adjust: horizontal drag with a vertical offset slows the rate (rate steps shown in a small popover while dragging).
- Values scrub without layout shift (tabular figures, fixed-width field).
- Semantics: `value`, `increasedValue`, `decreasedValue`, min, max, unit.

### 5.3 Capability-state wrapper

A single wrapper widget that takes a `CapabilityState` (available, limited, unsupported, unverified) plus `reason` and `limits`, and applies the visual and semantic treatment from §5.1 to any child control. Controls never implement capability styling themselves.

### 5.4 Badges (UX §12)

- Pill, height 20 dp, horizontal padding 8 dp, `label-sm` style, 1 dp border in the badge color, fill at 16% of the badge color.
- Badges: Preview, Derived, Original, Scene-linear, Display-referred, Stale, Unverified, ML, Experimental, Overlays not recorded, Overlays burned in.
- On images, badges sit on a `overlay.scrim` pill so they remain legible on any content.

### 5.5 Stage row (Processing)

```
┌──────────────────────────────────────────────────────┐
│ ● 5  Alignment            Complete   2m 14s     [⋮]  │
│      ECC · multiscale · ref: frame 4 · 7/7 frames    │
│      [Rerun] [Skip] [Settings] [Result]              │
└──────────────────────────────────────────────────────┘
```

- Left status glyph per state (not run, queued, running with determinate/indeterminate ring, complete, stale, skipped, failed, canceled).
- Stage number, name, status text, duration, overflow menu. Second line: settings summary in `text.secondary`. Action row appears when the row is expanded, or inline on expanded window class.
- Stale rows show a `status.warning` left border and a "Stale: Alignment settings changed" line.
- Min height 72 dp collapsed.

### 5.6 Origin marker (settings inheritance)

Small 16 dp glyph before a setting label: `G` (Global), `A` (Angle), `I` (Image) as a rounded-square monogram, plus a "revert to inherited" icon button when overridden. The marker has text semantics ("Value from Angle override").

### 5.7 Result card

- Thumbnail (16:9 crop or original aspect, user setting), badges row, metrics grid (2 columns), warnings list, actions (Compare, Open, Rerun).
- Metrics use `label-sm` + `value` pairs with units.

### 5.8 Job card (Queue)

- Title, project chip, status badge, overall progress bar (6 dp), current stage text, per-image progress (collapsible), elapsed/ETA, resource row (CPU, GPU, memory, temp storage when available), actions.
- Determinate progress where known. Indeterminate only when unknown, and the card says so ("Estimating...").

### 5.9 Message block

Four-part structure (UX §16.1): icon + **what happened** (`body-sm` semibold), **why** (`body-sm`), actions (buttons), **details** (collapsible `mono-sm`). Severity changes the leading icon and left border color only, never the text color.

### 5.10 Dialogs and sheets

- Dialog max width 560 dp; bottom sheet on compact, centered dialog on medium and expanded for the same content.
- Buttons are verb-labeled. Primary action on the right (dialog) or bottom (sheet). Destructive primary uses `status.danger`.
- **Compromise dialog** (UX §9.5): options are radio cards, each with a one-line quality label (`Full quality`, `Slower`, `Lower quality`) shown as badges. The lower-quality option is never preselected.

### 5.11 Scope panel

- Panel with title, scope type selector, settings button, and close.
- Resizable on expanded windows and on tablets. Fixed presets on compact.
- Footer line states the interpretation context, for example `Rec.709 · Limited · Linear→Gamma 2.4` (UX §5.6).
- Scope pixels come from the engine or native layer (see §9).

### 5.12 Compare view

- Split divider: 2 dp line with a 40 dp circular handle, draggable, with keyboard and semantic adjust actions.
- Pane labels top-left of each pane on a `overlay.scrim` pill: identity (stage, version), color pipeline, and Preview badge if applicable.
- Link icon toggles synchronized zoom/pan, default on.

### 5.13 Empty states and skeletons

- Empty: `display` title, one-line explanation, one primary action, optional secondary. Illustration is optional and neutral; no mascot.
- Loading: skeletons for grids and lists. Spinners only for operations under 2 seconds with unknown progress; longer operations show progress or a job entry.

## 6. Screen Layouts

Wireframes are structural. Dimensions are indicative; tokens in DESIGN.md govern spacing and sizes.

### 6.1 Camera: phone portrait

```
┌──────────────────────────────────┐
│ ▮82% · 41 GB · 36°C · 1:12:40 │ ← status strip (overlay style)
│ RAW+JPEG · 4032×3024 · HDR       │
│┌────────────────────────────────┐│
││                                ││
││        LIVE PREVIEW            ││
││   [histogram]      [grid]      ││ ← overlays on Texture
││        ◯ focus point           ││
││                                ││
││   ┌ Overlays not recorded ┐    ││
│└────────────────────────────────┘│
│ ISO 400 A │ 1/120 M │ EV 0 │ ...  │ ← parameter strip (scrolls)
│ ◄ ┈┈┈┈┈┈┈┈ | ┈┈┈┈┈┈┈┈ ►   400   │ ← dial (when a chip is active)
│ Still  Bracket  Merge  Pano  Time│ ← mode picker (scrolls)
│ [▦]        (  ◯  )         [1x]  │ ← gallery, shutter, lens/zoom
└──────────────────────────────────┘
```

- Preview aspect follows the selected capture aspect ratio, letterboxed on `surface.deep` (neutral family, DESIGN.md §3).
- Shutter: 72 dp outer ring, 56 dp inner. Mode-colored inner state: still = white, video = `status.danger` red, bracket = segmented ring showing step count.
- In Basic mode the parameter strip collapses to an EV control and a tap-to-focus affordance.

### 6.2 Camera: phone landscape

```
┌────────────────────────────────────────────────────────┐
│ status strip                                           │
│┌──────┐┌──────────────────────────────────────┐┌─────┐│
││ ISO  ││                                      ││Mode ││
││ SS   ││            LIVE PREVIEW              ││ pick││
││ EV   ││                                      ││     ││
││ WB   ││                                      ││( ◯ )││
││ AF   ││                                      ││ [▦] ││
│└──────┘└──────────────────────────────────────┘└─────┘│
└────────────────────────────────────────────────────────┘
```

- Parameter chips stack vertically on the left (thumb side for left-hand grip; mirror option in Settings). Shutter and mode on the right.

### 6.3 Library (compact and expanded)

```
Compact                          Expanded (list-detail)
┌─────────────────────┐          ┌──────┬──────────────────┬───────────┐
│ Search…       ⚙ ▤   │          │ Rail │ ▦▦▦▦▦▦▦▦         │ Preview   │
│ [RAW][2026][★4+] ✕  │          │      │ ▦▦▦▦▦▦▦▦         │ Metadata  │
│ ▦▦▦▦                │          │      │ ▦▦▦▦▦▦▦▦         │ Actions   │
│ ▦▦▦▦                │          └──────┴──────────────────┴───────────┘
│ ▦▦▦▦                │
├─────────────────────┤
│ Cam Lib Proj Queue ⋯│
└─────────────────────┘
```

- Grid cell: square crop or original aspect (setting), 2 dp gap. Badges in the top-left (type), bottom-right (rating, label).
- Selection mode replaces the top bar with count and actions.

### 6.4 Project detail: Pipeline tab

```
┌──────────────────────────────────────┐
│ ← Harbor Panorama        [Process ▸] │
│ Overview Sources Groups Pipeline ... │
│ ┌──────────────────────────────────┐ │
│ │ ● 1 Import          Complete     │ │
│ │ ● 2 Metadata        Complete     │ │
│ │ ● 3 Grouping        Complete     │ │
│ │ ● 5 Alignment       Stale  ⚠     │ │
│ │ ○ 6 Merging         Stale        │ │
│ │ — 8 Panorama reg.   Not run      │ │
│ │ ...                              │ │
│ └──────────────────────────────────┘ │
│ Run affected (3 stages, ~4 min)      │
└──────────────────────────────────────┘
```

- Pinned footer bar: primary action text states exactly what will run and the estimate (UX §9.1, §9.5).

### 6.5 Group and angle editor

- Grid of angles (compact: list). Selecting an angle opens the frame strip: thumbnails sorted by exposure, EV label under each, star on the reference frame, include toggle, weight field.
- Settings panel shows each setting with the origin marker (§5.6). Section "Overrides on this angle" lists only overridden settings.

### 6.6 Viewer

```
┌──────────────────────────────────────┐
│ ←  merged_hdr_v3        ⓘ   ⋮       │  ← auto-hides
│                                      │
│            IMAGE CANVAS              │
│        [Preview exposure +0.7 EV]    │
│                                      │
│ ◧  ▤  RGB  ⚑  ☀  ✎                   │  ← compare, hist, channels, clip, exposure, edit
└──────────────────────────────────────┘
```

- Canvas background per DESIGN.md §3.4. Display-mode badge ("HDR display active" or "SDR preview") sits top-right on a `overlay.scrim` pill.
- Loupe (pixel inspector): 120 dp circle offset above the finger, with coordinate and value readout below.

### 6.7 Editor: phone

```
┌──────────────────────────────────────┐
│ ←  IMG_4821 · Version 2    ↶ ↷  ⋮   │
│            CANVAS                    │
│                                      │
├──────────────────────────────────────┤
│  Light │ Color │ Detail │ Geo │ Local│  ← tool group tabs
│  Exposure       ─────●────── +0.35   │
│  Contrast       ───●──────── −12     │
│  Highlights     ────────●─── +44     │
│  …                                   │
└──────────────────────────────────────┘
```

- The tool panel height has three detents (collapsed, half, expanded). Dragging the handle changes detents.
- A "Modified only" filter chip appears above the sliders.

### 6.8 Editor: tablet

```
┌────────┬───────────────────────────┬───────────────┐
│History │                           │ Tool tabs     │
│Versions│          CANVAS           │ Sliders       │
│Snapshot│                           │ Curves, HSL…  │
│        │ [pipeline readout]        │               │
└────────┴───────────────────────────┴───────────────┘
```

- **Pipeline readout** (UX §11.7) is a persistent, single-line control under the canvas: `Working: ACEScg → Preview: Display P3 · Filmic → Output: sRGB`.

### 6.9 Task Queue

- Compact: vertical list of job cards, mini progress bar docked above the bottom bar on all other screens.
- Expanded: list left, job detail right (resources, logs, per-image progress).
- Log view: monospaced, virtualized, level filter chips (Info, Warning, Error), copy/export actions.

### 6.10 Export sheet

```
┌──────────────────────────────────────┐
│ Export                               │
│ Destination   Downloads/HDRer  ▸     │
│ Format        OpenEXR  ▸             │
│ Quality/Size  Half float · ZIP  ▸    │
│ Color         Scene-linear · ACEScg ▸│
│ Metadata      Keep · strip GPS  ▸    │
│ Naming        {project}_{date}  ▸    │
│ ──────────────────────────────────── │
│ Summary                              │
│ OpenEXR, 16-bit float, 8192×4096,    │
│ scene-linear ACEScg, ~210 MB,        │
│ metadata kept except GPS.            │
│ ⚠ Quality reduction: none            │
│            [Cancel]   [Export]       │
└──────────────────────────────────────┘
```

- The summary is generated from the same data object the exporter consumes, so it cannot drift from what is written.

## 7. Charts and Scopes Rendering

- **Histogram:** 256 bins display (engine computes at full precision, UI draws at panel width). Log-scale vertical option. Optional stop-based horizontal axis (EV) for scene-linear data.
- **Waveform / parade:** engine returns a 2-D intensity accumulation buffer (width × levels); UI maps it to a texture with a color ramp. Graticule lines at user-selected IRE or code values, drawn as a separate vector layer.
- **Vectorscope:** polar accumulation buffer plus graticule (skin-tone line, primaries and secondaries targets, with the gamut of the active color space).
- Scope update cadence follows UX §15 (at least 15 updates per second without preview frame drops). Computation is native/GPU on downsampled frames.
- Scope axes and units always visible. No decorative gradients.

## 8. States Library

| State | Visual | Examples |
|---|---|---|
| Loading (known) | Determinate bar or ring | Processing stage, export |
| Loading (unknown) | Indeterminate ring, plus text of what is happening | Capability scan |
| Progressive refinement | Subtle 2 dp animated edge or small "refining…" tag | Viewer, editor full-res render |
| Empty | §5.13 | Library, Projects, Queue |
| Error | Message block (§5.9) | Stage failure, export failure |
| Permission denied | Message block with "Open settings" | Camera, Library, Files |
| Offline | Not an error. Offline is the default. Cloud features show "Not connected" only inside their own settings | Sync |
| Stale | Left border `status.warning` + badge | Pipeline stages, results |
| Missing source | Distinct placeholder (hatched `surface.panel` with link-broken icon) | Library, Sources |

## 9. Flutter Implementation Rules

### 9.1 Rendering paths

| Content | Path | Notes |
|---|---|---|
| Camera preview | Native texture shown with a `Texture` widget (Android `SurfaceTexture`, iOS `CVPixelBuffer`-backed texture) | Avoid platform views for the main preview unless required. Verify frame pacing and latency on device [D] |
| Preview overlays: zebra, peaking, false color | Computed natively on the GPU (Metal, Vulkan/GL) and composited as an overlay texture | Not computed in Dart. Not embedded in captured media (Spec §6) |
| Scopes | Engine/native buffer → texture; graticule in `CustomPainter` | See §7 |
| Grids, guides, level, horizon, focus point, labels | Flutter widgets/`CustomPainter` over the preview | Wrap in `RepaintBoundary` |
| Library thumbnails | Cached decoded thumbnails (disk cache + bounded memory cache) via `Image` with `cacheWidth/Height` | Virtualized (`SliverGrid`, `ListView.builder`) |
| Viewer and editor canvas | Tiled rendering from the engine's multiresolution pyramid, displayed as textures or decoded tiles, with progressive refinement | Never decode a full-resolution frame into a Dart `ui.Image` for large files |
| HDR display output | Native layer or platform-specific rendering path where required for extended-range display | Flutter's own HDR output support must be verified for the targeted Flutter version. Treat HDR on-screen display as [D] until confirmed |

### 9.2 Performance rules

- No synchronous heavy work in `build`. No image decoding on the UI isolate.
- `RepaintBoundary` around any frequently updating overlay.
- Use `const` widgets and `ValueListenableBuilder`/fine-grained state to avoid rebuilding large trees on slider drags. Slider drags update a lightweight preview state; commits go to the edit model on release or at a throttled rate.
- Throttle engine requests from sliders (latest-wins, cancel in-flight preview renders via cancellation tokens, Spec §24).
- Frame budget: UI-thread work in interaction paths under 8 ms typical, 16 ms hard limit. Profile with Flutter DevTools and record results in TESTING.md [D].
- Impeller is the rendering backend where available. Verify custom painters and shaders on both platforms [D].

### 9.3 State and structure

- Presentation (widgets) depends on view models only. View models depend on domain interfaces. Domain talks to engine and native services through the abstractions defined in the spec's layering (Spec §1.2).
- The UI never calls FFI directly. All engine calls go through a repository/service layer that handles isolates, cancellation, and error mapping.
- Navigation uses a declarative router with typed routes. Deep links to projects, results, and the camera are supported for system integration (Spec §35.5).
- Platform-adaptive behavior (haptics, share sheet, file pickers, text selection) uses platform conventions. Visual design is the same on both platforms, so the app has one visual identity.

### 9.4 Theming and color management in the UI

- UI chrome is sRGB. Photographic content is displayed through the application's display transform, not through Flutter's color handling of arbitrary assets.
- Do not tint the canvas region. Overlays drawn over images use the overlay colors in DESIGN.md §6 and are not color-managed.
- Wide-gamut display of images (e.g. Display P3) requires an explicit native path. Confirm behavior per platform and record in DECISIONS.md [D].

### 9.5 Accessibility implementation

- Use `Semantics` with explicit labels, values, and actions on all custom painters and canvas controls.
- Provide `SemanticsAction.increase/decrease` on dials and sliders. Provide text summaries for scopes (UX §14).
- Focus order is defined for each screen and tested with a keyboard and a screen reader.
- Keyboard and pointer support on tablets and desktop-class devices (hover, shortcuts: undo/redo, zoom, compare toggle, next/previous frame).

## 10. Asset Management

- Vector assets for icons. Raster assets only for photographic samples (onboarding examples if any) in WebP/AVIF where supported.
- No bundled stock imagery that could be mistaken for user content.
- Fonts: Inter and JetBrains Mono, bundled as app assets (OFL), per DESIGN.md §4.1. No runtime font downloads. Record licenses in DECISIONS.md.
- ML models and LUTs are not UI assets. They are versioned engine resources with their own manifest (Spec §33.3, §33.7).

## 11. Quality Gates for UI

### 11.1 Automated [H]

- **Golden tests** for every component and every state in §5.0, in both surface families (chrome and neutral), dark and light themes, at 1.0× and 2.0× text scale, on compact and expanded widths.
- **Contrast, luminance-match, and color-vision tests** as defined in DESIGN.md §11.2.
- **Token lint** (no literals outside `hdrer_design`).
- **Semantics tests**: every interactive widget has a label and role; sliders expose value and range.
- **Layout tests**: no overflow errors at compact, medium, expanded, and at 200% text scale on non-camera screens.
- **Localization tests**: pseudo-locale (long strings, RTL) renders without clipping.

### 11.2 Device-based [D]

- Camera preview frame pacing with all overlays on, measured on reference devices.
- Overlay latency and update rate (UX §15).
- Gesture reliability (pinch, drag-on-focus-point, dial scrub) with gloves-off and in landscape.
- Display behavior: HDR badge accuracy, wide-gamut display, brightness changes, always-on dimming during time-lapse.
- Thermal behavior with UI active during long captures.
- Foldable posture and hinge handling, where such devices are available.
- Screen reader walkthrough of Camera, Pipeline, Editor, and Export on both platforms.

### 11.3 Definition of done for a UI task

- [ ] Uses only tokens and library components.
- [ ] All states designed and golden-tested.
- [ ] Works at all three window classes.
- [ ] Semantics and keyboard/focus verified.
- [ ] No heavy work on the UI isolate.
- [ ] Performance measured where in an interaction hot path.
- [ ] Strings externalized.
- [ ] [D] items recorded with device and OS in TESTING.md.

## 12. Open Questions

Record outcomes in DECISIONS.md.

- Whether the amber accent should differ per mode (still, video, bracket). Accent hue itself is decided in DESIGN.md.
- Exact 18% gray value for the canvas background, given the display transform.
- Camera preview path on each platform (Texture versus platform view) after latency measurements.
- Flutter HDR output support for the targeted Flutter version, or a native display layer.
- Widgetbook versus a custom gallery for the component catalog.
- Whether tablets get an extended navigation rail by default.
- Custom icon authoring workflow and owner.
