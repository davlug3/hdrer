# HDRer — Design System (Visual Identity and Tokens)

**Nocturnal Signal**: midnight-slate chrome, signal-amber focus, and neutral image fields.

This file is the **single source of truth for visual tokens**: color, type, spacing, radii, motion, and state styling.

Related documents:

- SPECIFICATION.md defines what the application does.
- UX.md defines how it behaves.
- UI.md defines components, screen layouts, and Flutter implementation rules. It consumes the tokens defined here and does not redefine them.

Precedence if documents conflict: SPECIFICATION.md, then UX.md, then DESIGN.md, then UI.md.

Values marked **(proposed)** are starting values to be confirmed on reference devices and recorded in DECISIONS.md. Contrast ratios quoted in this file were computed from the hex values (WCAG relative luminance). Re-verify them with the automated contrast test in §11.

Tags: **[H]** verifiable on a desktop host. **[D]** requires physical-device validation.

---

## 1. Visual Philosophy

The interface is built for long, focused sessions on phones and tablets. It combines the structural precision of a professional studio tool (adaptive panes, inspectors, precise numeric controls) with a distinct color identity inspired by low-light analog signal benches, warm tungsten indicators, and deep nocturnal slate.

```
 [ Nocturnal Slate Chrome ]                [ Neutral Image Fields ]
 - cool midnight undertones                - true gray (R = G = B)
 - muted steel text, hairline dividers     - never biases color judgment
 - signal amber for focus and activity     - luminance-matched to slate
```

Principles:

1. **Chrome has character, image fields have none.** Navigation, lists, settings, and queues carry the slate identity. Any region whose subject is photographic pixels is neutral (§3).
2. **Content first.** Chrome stays quiet and recessed so previews, results, and scopes command attention.
3. **Amber means "active," not "status."** Amber marks focus, selection, and activity. Status (success, warning, danger) uses separate semantic tokens, always paired with an icon (§2.3).
4. **Numbers are stable.** Values use tabular figures and fixed-width fields so nothing shifts while scrubbing.
5. **Adaptive density.** The same system scales from a compact phone to an expanded tablet without losing precision.
6. **Tokens, not literals.** No color, size, radius, duration, or text style appears inline in a widget (§10).

---

## 2. Color System

### 2.1 Token architecture

Three layers:

1. **Primitives:** raw hex values (this section).
2. **Semantic roles:** `surface.base`, `text.primary`, `accent.primary`, etc. Widgets use only these. Roles resolve to primitives through the active **theme** (dark or light) and **surface family** (chrome or neutral, §3).
3. **Component tokens:** per-component overrides, defined in UI.md.

### 2.2 Surface families (dark theme)

Two families with identical structure. Neutral values are **luminance-matched** to their slate counterparts (computed relative luminance), so switching between families does not change perceived brightness. Only chroma differs.

| Role | Chrome (slate) | Neutral | Purpose |
|---|---|---|---|
| `surface.deep` | `#0B0E13` | `#0E0E0E` | Outer void, canvas letterbox, modal backdrop |
| `surface.base` | `#12161F` | `#161616` | Primary panels, top and bottom bars, drawers |
| `surface.panel` | `#191F2C` | `#1F1F1F` | Active inspector cards, grouped controls |
| `surface.input` | `#0F131B` | `#131313` | Inputs, dropdown wells, search bars |
| `surface.hover` | `#202838` | `#282828` | Pointer hover |
| `surface.pressed` | `#263042` | `#303030` | Touch press |
| `border.hairline` | `#242C3A` | `#2C2C2C` | Dividers, card outlines |
| `border.strong` | `#333E52` | `#3E3E3E` | Elevated sheet edges, active hover borders |
| `overlay.scrim` | `#000000` at 60% | `#000000` at 60% | Modal scrim, and the pill behind labels and badges placed on images (40% in the light theme) |

Elevation is expressed by surface tier plus a hairline border, not by drop shadows.

### 2.3 Accent and semantic colors

| Role | Dark | Light | Purpose |
|---|---|---|---|
| `accent.primary` | `#F59E0B` | `#B45309` | Focus ring, active tab underline, selected state, scrubber needle, primary action fill |
| `accent.primaryHover` | `#FBBF24` | `#92400E` | Hover/press on primary controls |
| `accent.primarySoft` | `#2B2110` | `#FDF1DC` | Warm low-glare fill for selected items and active badges |
| `accent.secondary` | `#38BDF8` | `#0369A1` | Secondary selection, sync/link indicators |
| `status.success` | `#10B981` | `#047857` | Verified, completed, nominal |
| `status.warning` | `#FACC15` | `#8A6A00` | Possible quality impact, unverified capability, stale |
| `status.danger` | `#F43F5E` | `#BE123C` | Failed, blocked, destructive actions |
| `status.info` | `accent.secondary` | `accent.secondary` | Neutral information |

Rules:

- **Amber is never a status color.** `accent.primary` appears only on interactive/active state. Warning is `status.warning` (a clear yellow), and a warning always renders with a **triangle icon** and, for blocks, a left border.
- **Color is never the only signal.** Every status pairs hue with an icon and text. Warning (yellow) and accent (amber) are close in hue by design constraint, so the icon and text requirement is what separates them. Validate with color-vision simulation [H] (§11).
- `status.danger` is the **UI** error and destructive color. It is not used for clipping indicators. Clipping lives in the overlay pass (§6).
- `accent.primary` as text on dark surfaces uses `text.accent` (§2.5), never a darker variant.
- Primary buttons: fill `accent.primary`, label `#0B0E13` (dark) or `#FFFFFF` (light).

### 2.4 Identity colors (channels and labels)

Used for identity (which group, which angle, which label), never for status. Always paired with a text name where the color carries meaning (library color labels, group names).

| Token | Value | HDRer use |
|---|---|---|
| `identity.cobalt` | `#2563EB` | Color label 1; bracket group A |
| `identity.cyan` | `#0891B2` | Color label 2; bracket group B |
| `identity.emerald` | `#059669` | Color label 3; panorama angle identity |
| `identity.lime` | `#65A30D` | Color label 4; aux/secondary |
| `identity.violet` | `#7C3AED` | Color label 5; ambient/background |
| `identity.coral` | `#E11D48` | Color label 6; markers and flags |

Identity colors keep the same hue across themes. On light surfaces, verify 3:1 for graphical use and adjust per token if a pair fails [H].

### 2.5 Text colors

| Role | Chrome (dark) | Neutral (dark) | Light (chrome) | Light (neutral) | Use |
|---|---|---|---|---|---|
| `text.primary` | `#F1F5F9` | `#F0F0F0` | `#0F172A` | `#141414` | Titles, selected labels, primary readouts |
| `text.secondary` | `#94A3B8` | `#A8A8A8` | `#475569` | `#4A4A4A` | Inactive tabs, property labels, metadata |
| `text.tertiary` | `#7A8AA3` | `#8A8A8A` | `#5B6B80` | `#5E5E5E` | Unit suffixes (EV, ms, dB), timestamps, placeholders, helper text |
| `text.disabled` | `#5A677D` | `#6B6B6B` | `#94A3B8` | `#9A9A9A` | Disabled controls only |
| `text.accent` | `#FBBF24` | `#FBBF24` | `#92400E` | `#92400E` | Active timecodes, focal numeric values, highlighted indices |

Contrast rules:

- `text.primary`, `text.secondary`, and `text.tertiary` must meet **4.5:1** against every surface role they sit on, in both families and both themes.
- `text.disabled` is exempt (disabled controls) and must not carry required information. It must never be used for units, helper text, or placeholders. Use `text.tertiary` for those.
- For reference: the original `#5A677D` on `#12161F` is about 3.2:1, which is why information-bearing small text uses `text.tertiary` (about 5.2:1 on `surface.base` and about 4.7:1 on `surface.panel` in the chrome family).

### 2.6 Light theme (proposed)

| Role | Chrome (light) | Neutral (light) |
|---|---|---|
| `surface.deep` | `#E6E9EF` | `#E4E4E4` |
| `surface.base` | `#EEF1F6` | `#EDEDED` |
| `surface.panel` | `#F6F8FB` | `#F5F5F5` |
| `surface.input` | `#FFFFFF` | `#FFFFFF` |
| `surface.hover` | `#E3E8F0` | `#E2E2E2` |
| `surface.pressed` | `#D8DFEA` | `#D6D6D6` |
| `border.hairline` | `#D3D9E3` | `#D0D0D0` |
| `border.strong` | `#BAC3D1` | `#B5B5B5` |

Accent and status values for light are in §2.3. Light-theme values are proposed. All pairs must pass the contrast test before adoption [H].

---

## 3. Surface Families and Critical Viewing

### 3.1 Why two families

Cool-tinted surfaces next to an image bias the perceived white balance and tone of that image. The slate identity is kept for the application chrome. Anywhere a photograph is the subject, the surround is true neutral.

### 3.2 Rules

- **Neutral image field:** any rectangular region whose primary content is photographic pixels, plus a margin of at least 16 dp around it, uses the **neutral** family. This includes:
  - Viewer canvas
  - Editor canvas
  - Compare panes
  - Camera preview surround (letterbox)
  - Library grid and filmstrip area
  - Export preview pane
  - Frame strips for brackets and angles
  - Result card thumbnail frames
- **Critical viewing screens:** Viewer, Editor, and Compare use the neutral family for the **whole screen**, including panels, bars, and sheets. Peripheral tint affects perception, so there is no slate on these screens.
- **Chrome screens:** Projects, Processing (stage list), Task Queue, Files, Settings, and navigation use the chrome (slate) family. Image fields inside those screens still follow the neutral rule.
- Accent and status colors are the same in both families.
- Transitions between families cross-fade at `motion.standard` (or switch instantly with reduce motion).

### 3.3 User setting

Settings → Color → **Interface tint**:

| Option | Behavior |
|---|---|
| Auto (default) | Rules in §3.2 |
| Always neutral | Neutral family everywhere |
| Always slate | Chrome family everywhere, including critical viewing screens. A one-line note states the effect on color judgment |

### 3.4 Canvas backgrounds

The image canvas background is user-selectable and independent of the surface family:

| Option | Value |
|---|---|
| Black | `#000000` |
| 18% gray | `#777777` (proposed; confirm against the active display transform) |
| Mid gray | `#808080` |
| Checkerboard | Neutral gray tiles for transparency (e.g. panorama boundaries) |

---

## 4. Typography

### 4.1 Typefaces (decision, record in DECISIONS.md)

- **UI:** Inter, bundled as an app asset (OFL license). Use its tabular-figure feature wherever numbers can change.
- **Mono:** JetBrains Mono, bundled (OFL license), for logs, error codes, hashes, formulas, and timecodes.
- Fallbacks: system sans (Roboto / SF Pro) and system monospace.
- Both families are bundled, so there is no runtime font download and the app stays fully offline.

### 4.2 Scale (sp / line height)

Base scale is the compact and medium window class. Expanded (tablet) uses the denser values in the right column.

| Token | Compact/Medium | Expanded | Weight | Use |
|---|---|---|---|---|
| `caption-xs` | 11 / 14 | 10 / 12 | Medium | Micro-labels, overlay labels |
| `body-xs` | 12 / 16 | 11 / 14 | Regular | Timestamps, secondary metadata |
| `body-sm` | 14 / 20 | 12 / 16 | Regular | Default body, list rows, inputs |
| `label-sm` | 13 / 18 | 12 / 16 | Medium | Field labels, inactive tabs, chips |
| `mono-sm` | 13 / 18 | 12 / 16 | Mono | Logs, codes, hashes |
| `value` | 16 / 20 | 14 / 18 | Semibold, tabular | Parameter values |
| `value-lg` | 22 / 26 | 20 / 24 | Semibold, tabular | Camera dial readout |
| `header-sm` | 15 / 20 | 13 / 18 | Semibold | Panel titles, inspector sections |
| `header-md` | 17 / 22 | 15 / 20 | Semibold | Dialog and sheet headers |
| `display` | 28 / 36 | 28 / 36 | Semibold | Empty-state titles |

Rules:

- Body text on non-camera screens is never below 12 sp in the Expanded column and never below 14 sp in the Compact column.
- Units are always shown and set in `text.tertiary` after the value.
- Text honors system font scaling up to 200% on non-camera screens. Camera-screen critical controls clamp scaling at a documented maximum (UX §14).
- Timecodes and counters use `mono-sm` or tabular `value`.

---

## 5. Spacing, Sizing, Radii, Elevation

Units are **dp** (Flutter logical pixels).

| Token | Values |
|---|---|
| Spacing scale | 4, 8, 12, 16, 24, 32, 48 |
| Edge padding | 16 (compact), 24 (medium), 32 (expanded) |
| Radius `sm` / `md` / `lg` | 4 / 8 / 12 |
| Sheet top radius | 12 |
| Dialog radius | 4 (centered dialogs) |
| Pill radius | 999 |
| Hairline | 1 |
| Focus ring | 2, offset 2, `accent.primary` |
| Icon sizes | 16, 20, 24, 32 |
| Minimum touch target | **48 × 48** (56 × 56 for in-capture controls) |

Touch targets are always at least the minimum regardless of how small the visible glyph is (16-20 dp icons keep a 48 dp hit area).

Component dimensions that pair with these tokens (slider thumb, track, dial height, etc.) are in UI.md §5.

---

## 6. Monitoring Overlay Colors

Overlays render in a separate pass that does not depend on the surface family or theme. Defaults are configurable, and each has a color-vision-safe preset.

| Overlay | Default | Notes |
|---|---|---|
| Highlight clipping | `#FF3B30` | Configurable |
| Shadow clipping | `#3B82F6` | Configurable |
| Zebra | White and black diagonal at 45° | Two thresholds distinguished by stripe direction, not color |
| Focus peaking | `#FFEB3B` | At least 5 selectable colors |
| False color | Fixed standard palette | Always with an on-screen legend |
| Grids and guides | White at 40%, with outline pass | Visible on bright scenes |
| Scope traces | R, G, B channel-true; luma white | On `surface.deep` at 85% opacity |

Overlay colors are not drawn from `status.*` or `identity.*`.

---

## 7. Badges

Badge colors are reserved for these labels only (UX §12). Do not use them for decoration.

| Badge | Dark | Light |
|---|---|---|
| Preview | `#B58BD6` | `#7A4FA0` |
| Derived | `#6FB7B0` | `#2E7B74` |
| ML | `#D68BA9` | `#A04F70` |
| Stale | `status.warning` | `status.warning` |
| Unverified | `status.warning` | `status.warning` |
| Original, Scene-linear, Display-referred | `text.secondary` outline | `text.secondary` outline |
| Experimental | `status.warning` outline | `status.warning` outline |

Style: pill, 20 dp high, 8 dp horizontal padding, `label-sm`, 1 dp border in the badge color, fill at 16% of that color. On images, badges sit on a scrim pill.

---

## 8. Interaction States

Roles resolve through the active family. The amber selected state is the same in both.

| State | Surface | Border | Text | Indicator |
|---|---|---|---|---|
| Default | `surface.panel` | `border.hairline` | `text.secondary` | None |
| Hover (pointer) | `surface.hover` | `border.strong` | `text.primary` | Subtle lift |
| Pressed (touch) | `surface.pressed` | `accent.primary` | `text.primary` | Amber edge, slight press scale (0.98) |
| Focused | Unchanged | Unchanged | Unchanged | 2 dp `accent.primary` ring, offset 2 |
| Active / Selected | `accent.primarySoft` | `accent.primary` | `text.primary` | Amber border and warm tint |
| Disabled | `surface.base` | `border.hairline` at 60% | `text.disabled` | 40% opacity, reason available (UX §5.4) |
| Loading | Unchanged | Unchanged | Unchanged | Progress indicator (determinate if known) |
| Error | `surface.panel` | `status.danger` | `text.primary` | Danger icon plus message block (UI.md §5.9) |
| Stale | `surface.panel` | `status.warning` (left border, 2 dp) | `text.primary` | Warning icon plus "Stale" badge |

---

## 9. Motion

| Token | Duration | Curve (Flutter) | Use |
|---|---|---|---|
| `motion.instant` | 0 ms | none | Reduce-motion substitute |
| `motion.fast` | 120 ms | `Curves.easeOut` | State changes |
| `motion.standard` | 200 ms | `Curves.easeInOut` | Family cross-fades, expanders |
| `motion.sheet` | 220 ms | `Cubic(0.2, 0.8, 0.2, 1.0)` | Drawers and sheets |

Rules:

- Motion communicates state change only.
- Reduce motion replaces slides and scale transitions with a cross-fade at `motion.fast`.
- The camera preview path is never animated (UX §4.4).
- Gestures:
  - Canvas: single-finger pan, two-finger pinch zoom, double-tap toggles fit and 100%, long-press opens the pixel loupe.
  - Lists and strips: long-press drag reorders.
  - Horizontal scroll tracks keep a 16 dp inset from the screen edge to avoid system back-gesture conflicts.
  - Bottom insets use `SafeArea` / `MediaQuery.viewPadding`.

---

## 10. Layout Tokens and Adaptive Architecture

### 10.1 Window classes

| Class | Width | Typical device | Navigation | Panels |
|---|---|---|---|---|
| Compact | < 600 dp | Phone portrait | Bottom bar | Contextual bottom sheets |
| Medium | 600-839 dp | Large phone landscape, small tablet, folded | Rail | Collapsible 320 dp drawers from 48 dp rails |
| Expanded | ≥ 840 dp | Tablet, unfolded foldable | Rail | Docked left (280 dp) and right (360 dp) panes |

Height class is also evaluated. Height under 480 dp (phone landscape) never receives a tablet layout based on width alone. A desktop tier (≥ 1200 dp) exists only if a Flutter desktop build is added to SPECIFICATION.md.

### 10.2 Panel and sheet behavior

- **Bottom sheets:** top radius 12 dp, grab bar, drag-dismissible, detents **collapsed / 40% / 85%** of height. A sheet never fully covers the canvas on critical viewing screens (the canvas remains visible at 40%).
- **Drawers (Medium):** 48 dp rail expands into a 320 dp drawer in `surface.base` with `border.strong`.
- **Docked panes (Expanded):** 0 dp gap, hairline dividers.
- **Dialogs:** centered (max 560 dp wide) on Medium and Expanded, `surface.base`, 1 dp `border.strong`, 4 dp radius. Compact converts the same content to a bottom sheet.

### 10.3 Token delivery (Flutter)

Tokens live in one package, `hdrer_design`, delivered through `ThemeData` and a `ThemeExtension`. Widgets read roles only.

```dart
enum SurfaceFamily { chrome, neutral }

@immutable
class HdrerTokens extends ThemeExtension<HdrerTokens> {
  const HdrerTokens({
    required this.surface, required this.text, required this.border,
    required this.accent, required this.status, required this.identity,
    required this.space, required this.radius, required this.motion,
    required this.type,
  });
  // role groups, copyWith, lerp
}

/// Wraps a subtree and resolves surface roles from the given family.
class SurfaceScope extends InheritedWidget {
  const SurfaceScope({super.key, required this.family, required super.child});
  final SurfaceFamily family;
  static SurfaceFamily of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<SurfaceScope>()?.family
          ?? SurfaceFamily.chrome;
  @override
  bool updateShouldNotify(SurfaceScope o) => family != o.family;
}

extension HdrerThemeX on BuildContext {
  HdrerTokens get tokens => Theme.of(this).extension<HdrerTokens>()!;
  // surface roles resolve through SurfaceScope.of(this)
}
```

Usage:

- Critical viewing screens wrap their body in `SurfaceScope(family: neutral)` (when Interface tint is Auto).
- An image field inside a chrome screen wraps its region in the same scope plus the 16 dp margin.
- The Interface tint setting overrides the family at the root.

---

## 11. Accessibility and Quality Gates

### 11.1 Requirements

- Contrast: text 4.5:1, essential icons and overlay labels 3:1, in both families and both themes, and over the camera preview (use an outline or scrim).
- Color-vision safety: status never relies on hue alone. Clipping, peaking, zebra, and false color each ship a color-vision-safe preset.
- Reduce motion, font scaling (up to 200% off-camera), and screen-reader labels per UX §14.
- Identity colors always have text names where they carry meaning.

### 11.2 Automated checks [H]

- **Contrast test:** every text/surface and icon/surface token pair, for chrome and neutral, dark and light. Fails the build on a miss.
- **Luminance-match test:** each neutral surface within a documented tolerance of its chrome counterpart's relative luminance.
- **Color-vision simulation:** golden screenshots under protanopia, deuteranopia, and tritanopia filters for the status, badge, and selected states. Warning and accent must remain distinguishable by icon and text.
- **Token lint:** build fails on `Color(0x…)`, `Colors.`, raw `EdgeInsets`/`Duration` numbers, or raw font sizes outside `hdrer_design`.
- **Golden tests:** components in every state, in both families, both themes, at 1.0× and 2.0× text scale, compact and expanded.

### 11.3 Device checks [D]

- Perceived neutrality of image fields on at least one OLED and one LCD reference device (and with the system's color/night mode off and on).
- Brightness and legibility of overlays and amber focus ring outdoors.
- Display-P3 devices: confirm UI chrome stays sRGB-interpreted and does not oversaturate amber.

---

## 12. Reserved: Timeline-Style Components

These specs are retained from the previous DESIGN.md. They apply only to **frame strips, bracket and angle strips, sequence/time-lapse review, and the video playback scrubber**. A full multi-track editor, mixer, and transport are not in SPECIFICATION.md. If you add them, define the feature in the spec first.

- **Playhead / scrubber needle:** 2 dp `accent.primary`, with a 12 dp touch handle (48 dp hit area).
- **Selected segment or frame:** 1.5 dp `accent.primary` border over an `accent.primarySoft` tint, with 12 dp edge handles on touch.
- **Strip header gutter:** 44 dp sticky badge gutter on compact, 96 dp on medium, 180 dp on expanded.
- **Timecode text:** `mono-sm`, `text.accent` when active.
- **Identity:** strips use `identity.*` colors for group/angle identity, with the name shown in the header.
- **Sliders and scrubbers:** compact and medium use a 6 dp track, 20 dp thumb, and tap-to-open precision entry. Expanded uses a 4 dp track and 12 dp thumb with drag-scrub numeric fields.

---

## 13. Decisions to Record in DECISIONS.md

1. Amber is the interactive accent only. Status colors are separate. Warning is yellow plus a triangle icon. Verify under color-vision simulation, and change `status.warning` if it fails.
2. Two surface families (chrome, neutral) with luminance-matched values, plus the Interface tint setting.
3. Inter and JetBrains Mono, bundled (OFL).
4. Units are dp/sp. Window classes 600/840 dp plus height class. No desktop tier unless a desktop build is added.
5. Touch targets 48 dp (56 dp in capture).
6. `text.tertiary` for information-bearing small text. `text.disabled` for disabled controls only.
7. Light theme tokens (proposed) pending contrast tests.

## 14. Open Questions

- Does `status.warning` (`#FACC15`) remain clearly distinguishable from `accent.primary` (`#F59E0B`) under all three color-vision simulations, or should warning move to another hue?
- Is amber `#F59E0B` visually stable on Display-P3 OLED panels, or does it need an sRGB-clamped variant?
- Exact value of the 18% gray canvas against the active display transform.
- Whether the light theme ships in the first release.
- Whether the full-neutral Editor and Viewer feel disconnected from the slate chrome in testing, and whether a very low-chroma bridge tone is needed for the Editor's panels.
