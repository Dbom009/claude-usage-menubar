# Handoff: Claude Usage — macOS Menu Bar Popover

## Overview
A macOS menu bar utility that lets a user check their Claude usage at a glance in under two seconds.
It consists of two pieces:

1. **A menu bar (status) item** that pins live usage numbers into the system menu bar.
2. **A 320pt-wide popover** that opens from that item, showing three usage meters (current session,
   weekly across all models, weekly for Fable), each with a reset time, plus a footer with a
   settings gear, a last-updated / manual-refresh control, and an "Open Claude" action.
   The gear opens a native-style menu for pinning options, notifications, launch at login,
   pause monitoring, preferences, and quit.

## About the Design Files
The file in this bundle is a **design reference created in HTML** — a prototype that shows the
intended look, density, and behavior. It is **not production code to copy**. The task is to
**recreate this design in the target codebase's environment** using its established patterns and
libraries. For a macOS menu bar utility that most likely means **SwiftUI/AppKit**
(`NSStatusItem` + `NSPopover` or a `MenuBarExtra` scene), where the HTML values below map onto
native materials, SF Pro, and SF Symbols. If the app instead lives in Electron/Tauri, recreate it
with the project's existing component and styling conventions. Where a native control exists
(vibrancy material, `NSMenu`, SF Symbols), prefer the native control over reproducing the HTML.

## Fidelity
**High-fidelity.** Colors, type sizes, weights, paddings, corner radii, and interaction states are
final and should be matched precisely. Two deliberate exceptions:

- The surrounding desktop, wallpaper gradient, fake app menus ("Claude / File / Edit / View /
  Window / Help") and the clock item are **mock context only** — they represent the OS, not
  anything to build.
- The icons in the prototype are hand-drawn SVG stand-ins. Use **SF Symbols** in the real app:
  `gearshape` (settings), `arrow.clockwise` (refresh), `arrow.up.forward.app` or
  `arrow.up.right.square` (Open Claude), `checkmark` (menu check marks).

## Screens / Views

### 1. Menu bar status item
**Purpose:** the two-second read. Usage visible without opening anything.

**Layout:** a horizontal row of items in the status area, 13px text, 5px gap between elements,
2px vertical / 6px horizontal padding, 4px corner radius. While the popover is open the item shows
the standard selected-state highlight (in the mock: `rgba(255,255,255,0.22)` background).

**Contents (default state, "Session only"):**
- A 9×9px filled circle, corner radius 50%, colored with the **session meter's** color
  (`#D97757`, or `#E0A33B` when session usage ≥ the warning threshold).
- `34%` — 13px, weight 500, tabular numerals, `rgba(255,255,255,0.9)`.
- `· 3h 29m` — countdown to the session reset, 13px, tabular numerals,
  `rgba(255,255,255,0.72)`. Shown whenever "Show reset countdown" is on, regardless of how many
  meters are pinned, and always sits last — at the far right of the item.

**Pinned variants (set from the gear menu):**
| Pinned | Item reads |
| --- | --- |
| Session only (default) | `● 34% · 3h 29m` |
| Session + weekly | `● 34% · W 61% · 3h 29m` |
| Session + Fable | `● 34% · F 78% · 3h 29m` |
| All three | `● 34% · W 61% · F 78% · 3h 29m` |

Extra meters beyond the session are
prefixed with a single letter — `W` for weekly all models, `F` for weekly Fable — 13px weight 500
in `rgba(255,255,255,0.72)`, with the percentage itself at `rgba(255,255,255,0.9)`. Separators are
a `·` in the same secondary color.

### 2. Usage popover
**Purpose:** the full read — all three meters, their reset times, and the tertiary actions.

**Container:**
- Width **320px**, corner radius **10px**, `overflow: hidden`.
- Background: translucent dark — `rgba(30,30,30,0.85)` over `backdrop-filter: blur(32px) saturate(170%)`.
  In AppKit this is a vibrancy material (`.popover` / `.hudWindow` with dark appearance), not a flat color.
- Border: **0.5px** `rgba(255,255,255,0.14)` hairline. **No drop shadow in the design** — the system
  popover shadow is fine.
- Anchor arrow above the popover: 11×6px triangle in `rgba(58,58,58,0.9)`, pointing up, horizontally
  aligned to the center of the status item. In AppKit `NSPopover` draws this for you.

**Meter section** (repeated 3×, separated by full-bleed 0.5px `rgba(255,255,255,0.12)` dividers):
- Padding: `12px 12px 13px`. Vertical gap between the three rows inside: **6px**.
- Row 1 — label + percentage, `space-between`, baseline-aligned, 8px min gap:
  - Label: 13px / 16px line-height, weight **590** (SF Pro semibold), letter-spacing −0.08px,
    `rgba(255,255,255,0.95)`.
  - Percentage: 13px / 16px, weight 500, tabular numerals, `rgba(255,255,255,0.95)`.
- Row 2 — progress bar: full width, **5px** tall, corner radius 3px, `overflow: hidden`.
  - Track: `rgba(255,255,255,0.13)`.
  - Fill: width = usage percentage; `#D97757` (Claude coral) below the threshold,
    `#E0A33B` (amber) at or above it. Same 5px height and 3px radius.
- Row 3 — reset text: **11px** / 14px, `#9E9E9E` (≈5.9:1 on the popover background — do not lighten
  the background or darken this text without re-checking 4.5:1).

**Meter content (exact copy):**
| Label | Percentage | Reset text |
| --- | --- | --- |
| Current session | 34% | Resets 3:00 PM |
| Weekly — all models | 61% | Resets Thu 9:00 AM |
| Weekly — Fable | 78% | Resets Thu 9:00 AM |

Labels use an em dash with spaces: `Weekly — all models`.

**Footer row** (below a 0.5px `rgba(255,255,255,0.12)` divider):
- Padding **6px**, single row, vertically centered, 2px gap; a flexible spacer pushes the last
  button to the right.
- **Gear button** (left): 15×15 icon, `rgba(255,255,255,0.72)`, 5px/6px padding, 5px radius.
  Hover: background `rgba(255,255,255,0.10)`, icon `#fff`. `aria-label`/accessibility label "Settings".
  Opens the settings menu.
- **Refresh button**: 13×13 circular-arrow icon + label, 5px gap, **11px** / 14px text, `#9E9E9E`.
  Hover: background `rgba(255,255,255,0.10)`, text `#C8C8C8`. Label shows the last successful
  refresh: **"Updated 1 min ago"** at rest, **"Updating…"** while in flight, **"Updated just now"**
  after success. The icon spins (360°, 0.7s, linear, infinite) only while refreshing.
- **"Open Claude" button** (right): 13px / 16px, weight 500, letter-spacing −0.08px,
  `rgba(255,255,255,0.92)`, with an 11×11 arrow-out icon after the text, 5px gap. 5px/7px padding,
  5px radius. Hover: background `rgba(255,255,255,0.10)`, text `#fff`.

Cursor stays the default arrow on all controls (native app behavior, not a pointer).

### 3. Settings menu (opened by the gear)
**Purpose:** everything that isn't the at-a-glance read — what to pin, alerts, lifecycle.

Implement as a real `NSMenu` if possible; the mock reproduces its geometry:
- Width **238px**, corner radius 7px, padding 5px, 1px gap between rows.
- Background `rgba(44,44,44,0.9)` + `blur(32px) saturate(170%)`, 0.5px `rgba(255,255,255,0.14)` border.
- Anchored to the bottom-left of the popover, 4px below it, 2px in from its left edge (i.e. under the gear).
- Rows: 13px / 18px, letter-spacing −0.08px, `rgba(255,255,255,0.95)`, padding `3px 9px`, radius 4px,
  hover background `rgba(255,255,255,0.12)`.
- Check mark: 11×11 glyph in a fixed-width leading column, 7px gap; hidden (opacity 0) when off.
  Rows without a check mark are indented to align with checked rows (27px leading padding).
- Section label "Pin in menu bar": **11px** / 14px, `#9E9E9E`, padding `4px 9px 3px`.
- Dividers: 0.5px `rgba(255,255,255,0.14)`, 4px margin above and below.

**Items in order:**
1. *Pin in menu bar* (section label)
2. Current session — checkable, on by default
3. Weekly — all models — checkable
4. Weekly — Fable — checkable
5. Show reset countdown — checkable, on by default
6. — divider —
7. Notify at 80% — checkable, off by default
8. Launch at login — checkable, off by default
9. Pause monitoring — checkable, off by default
10. — divider —
11. Preferences… (no check mark; opens a settings window — not designed yet)
12. Quit Claude Usage — with right-aligned `⌘Q` in `#9E9E9E`, 14px left padding from the label

## Interactions & Behavior
- **Click status item** → toggle the popover; item takes the selected highlight while open.
  Clicking outside or pressing Esc dismisses it (standard `NSPopover` transient behavior).
- **Click gear** → toggle the settings menu. In the prototype it toggles on repeat clicks; in the
  real app use the standard menu dismissal (click-out, Esc, item selection).
- **Toggle a pin item** → the menu bar item updates immediately. Note the prototype allows unpinning everything, which leaves only the colored dot — decide
  in implementation whether at least one pin should be enforced.
- **Toggle "Show reset countdown"** → adds/removes the `· 3h 29m` segment. With all three meters
  pinned and the countdown on, the item is at its widest — watch for crowding on small menu bars.
- **Click refresh** → set label to "Updating…", spin the icon, fetch; on success set "Updated just
  now" and re-render the meters. Prototype uses a fixed 900ms delay as a stand-in for the request.
  Repeat clicks are ignored while a refresh is in flight. Needs an error state, not designed yet —
  suggest "Couldn't update" in the same 11px slot with the amber color.
- **Click "Open Claude"** → open the Claude app or claude.ai, then close the popover.
- **Amber threshold** → any meter at or above the threshold (default **80%**) switches its bar, and
  the status-item dot if it's the session meter, from coral to amber. With "Notify at 80%" on, fire
  a local notification when a meter first crosses it (once per period, not per refresh).
- **Pause monitoring** → stop polling; keep the app running. Not yet designed: how the status item
  should look while paused (grayed-out numbers vs. an empty state).
- **Quit Claude Usage / ⌘Q** → terminate the app.
- Hover states are the only pointer feedback; no transitions are specified other than the refresh spin.
- Layout is fixed-width; no responsive behavior.

## State Management
Per-session UI state:
- `menuOpen: Bool` — settings menu visibility.
- `refreshing: Bool` — request in flight; drives the spin and blocks re-entry.
- `updatedLabel: String` — "Updated 1 min ago" / "Updating…" / "Updated just now"; derive from a
  `lastUpdatedAt: Date` in the real app and re-render it on a timer.

Persisted preferences (`UserDefaults`):
- `pins: { session: Bool, weekly: Bool, fable: Bool }` — default `{true, false, false}`.
- `showCountdown: Bool` — default `true`.
- `notifyAt80: Bool`, `launchAtLogin: Bool`, `paused: Bool` — default `false`.
- `warnAt: Int` — warning threshold percentage, default `80`.

Data (from the usage API — endpoint not specified in this design):
- For each of the three meters: `percent: Int (0–100)`, `resetsAt: Date`.
- Derived: percentage string, bar width, bar color, "Resets 3:00 PM" / "Resets Thu 9:00 AM" text
  (same-day resets show time only; later resets show weekday + time), and the countdown string
  (`3h 29m`) for the status item.
- Poll on an interval plus on popover open; skip while paused.

## Design Tokens
**Colors**
| Token | Value | Use |
| --- | --- | --- |
| Accent / coral | `#D97757` | Progress fill, status dot, links |
| Warning / amber | `#E0A33B` | Progress fill and dot at ≥ threshold |
| Popover background | `rgba(30,30,30,0.85)` + blur | Popover material |
| Menu background | `rgba(44,44,44,0.9)` + blur | Settings menu material |
| Menu bar background | `rgba(28,28,30,0.62)` + blur | Mock only |
| Primary text | `rgba(255,255,255,0.95)` | Meter labels, percentages, menu rows |
| Text on buttons | `rgba(255,255,255,0.92)` → `#fff` on hover | "Open Claude" |
| Secondary text | `#9E9E9E` | Reset text, updated label, section label, ⌘Q |
| Secondary hover | `#C8C8C8` | Refresh label hover |
| Icon default | `rgba(255,255,255,0.72)` → `#fff` on hover | Gear |
| Bar track | `rgba(255,255,255,0.13)` | Meter track |
| Hairline divider | `rgba(255,255,255,0.12)` (popover), `rgba(255,255,255,0.14)` (menu) | Dividers |
| Container border | `rgba(255,255,255,0.14)`, 0.5px | Popover + menu edge |
| Hover fill | `rgba(255,255,255,0.10)` (footer), `rgba(255,255,255,0.12)` (menu rows) | Row/button hover |
| Selected status item | `rgba(255,255,255,0.22)` | Item while popover open |

**Typography** — SF Pro Text / system sans (`-apple-system`), antialiased.
| Role | Size / line-height | Weight | Tracking |
| --- | --- | --- | --- |
| Meter label | 13 / 16 | 590 (semibold) | −0.08px |
| Percentage, menu rows, buttons | 13 / 16–18 | 500 | −0.08px |
| Secondary (reset, updated, section label) | 11 / 14 | 400 | 0 |

Numerals use `font-variant-numeric: tabular-nums` (SF's monospaced digits) everywhere a number can
change. **Nothing below 11px.**

**Spacing** — 2, 5, 6, 7, 9, 12, 13, 14px. Section padding 12px (13px bottom); footer and menu
padding 6px / 5px; intra-section gap 6px.

**Radii** — popover 10px, menu 7px, buttons/rows 4–5px, progress bar 3px (5px tall), status dot 50%.

**Borders / hairlines** — 0.5px throughout; dividers are full-bleed inside the popover.

**Shadows** — none authored. Rely on the system popover/menu shadow.

**Motion** — refresh icon: `rotate(360deg)`, 0.7s, linear, infinite, only while refreshing.

## Assets
No image assets. All icons are placeholder SVGs drawn in the prototype and should be replaced with
SF Symbols (`gearshape`, `arrow.clockwise`, `arrow.up.forward.app`, `checkmark`). If the app uses
Anthropic brand assets for its status icon or app icon, take them from the existing brand system in
your codebase — the coral dot in this design is a stand-in for the pinned-usage indicator, not a logo.

## Files
- `Claude Usage Popover.dc.html` — the full design reference: mock desktop + menu bar, the status
  item in its four pinned states, the popover, the settings menu, and the working refresh
  interaction. Open it in a browser; the markup is at the top of the file and the interaction logic
  is in the script block at the bottom. The tweak values `pinned`, `sessionPct`, `weeklyAllPct`,
  `weeklyFablePct`, and `warnAt` in that script's `data-props` document the ranges the design must
  handle (including a meter crossing the amber threshold).
- `screenshots/01-popover-default.png` — default state: status item pinned to session only
  (`● 34% · 3h 29m`), popover with all three meters and the footer.
- `screenshots/02-menu-bar-all-pinned.png` — all three meters pinned, settings menu open with the
  pin rows checked. Item reads
  `● 34% · W 61% · F 78% · 3h 29m`.
- `screenshots/03-settings-menu-full.png` — the settings menu in full, including Preferences… and
  Quit Claude Usage with ⌘Q.

## Open questions for the designer
1. Paused state: how should the status item render while monitoring is paused?
2. Refresh failure: copy and treatment for an error in the 11px "Updated" slot.
3. Preferences… window is referenced but not designed.
4. Should at least one meter always stay pinned?
