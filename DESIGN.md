## 1. Visual Philosophy & Design Identity

The interface is engineered for deep, sustained creative and technical immersion across desktop workstations, tablets, and mobile screens. It pairs the structural precision of a pro-grade studio tool—docked/adaptive panes, multi-track chronologies, and inspector controls—with a distinct, high-craft color identity inspired by **low-light analog signal benches, warm tungsten indicators, and deep nocturnal slate**.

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

Designed for immediate visual separation across multi-track timelines, layers, tags, or data streams:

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
| **Tablet** | `768px – 1023px` | Split-pane hybrid (Canvas + Timeline) | Compact top bar + rail toggles | Collapsible side drawers (`320px`) |
| **Mobile** | `< 768px` | Stacked vertical studio | Compact top bar + bottom dock | Contextual bottom sheets (`40%` / `85%`) |

### 4.2 Desktop Layout (`>= 1024px`)

```
+-----------------------------------------------------------------------+
| [Global Bar & Workspace Switcher]                   [Primary Action]  |
+-----------------------------------------------------------------------+
| [Left Pane]         | [Center Pane]             | [Right Pane]        |
| Library / File Tree | Primary Viewport / Canvas | Inspector & Controls|
+-----------------------------------------------------------------------+
| [Bottom Pane: Multi-Track Timeline / Sequencer]         [Level Meter] |
+-----------------------------------------------------------------------+

```

### 4.3 Tablet Layout (`768px – 1023px`)

* Keeps the **Viewport/Canvas** and **Timeline/Sequencer** visible in a vertical split.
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
| [00:09:13]  [ |<  |>  >| ]    |  <- Transport & Scrubber Bar (44px)
+-------------------------------+
| [C1] [====Clip====][==Clip==] |
| [A1] [~~~~Waveform~~~~~~~~~~] |  <- Touch Timeline (35% - 40% height)
| [A2] [~~~~Layer~~~~~~~~~~~~~] |
+-------------------------------+
| [Library] [Edit] [Fx] [Mix]   |  <- Bottom Tool Switcher (56px)
+-------------------------------+

```

* Selecting a tool or timeline item opens a bottom sheet (`#12161F`, `12px` top radius) over the lower workspace while keeping the top viewport visible for real-time feedback.

---

## 5. Touch & Ergonomic Component Specs

* **Touch Targets**: All interactive buttons, track toggles, and tabs provide at least a `44px × 44px` hit area on `< 1024px` screens while keeping visual icons compact (`16px–20px`).
* **Sliders & Scrubbers**: Desktop uses a `4px` track and `12px` thumb with click-drag numeric scrubbing; tablet and mobile use a `6px` track, `20px` thumb, and tap-to-open precision input.
* **Timeline Segments & Headers**: Selected segments show a `1.5px` `#F59E0B` border and `#2B2110` tint shift, with `12px` edge handles on touch screens. Track headers scale from `180px` (desktop) to `96px` (tablet) to a `44px` sticky badge gutter (mobile).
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

* **Timeline & Canvas**: Support wheel pan/zoom and drag scrubbing on desktop; support single-finger pan, two-finger pinch-zoom, and long-press drag reordering on touch devices.
* **Safe Areas**: Honor `env(safe-area-inset-bottom)` and inset horizontal scroll tracks slightly from screen edges to prevent OS back-gesture conflicts.
* **Motion**: Use fast, crisp transitions (`120ms ease-out` for states; `220ms cubic-bezier(0.2, 0.8, 0.2, 1)` for drawers and sheets).
