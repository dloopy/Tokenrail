# Menu bar panel: implementation plan

> **For agentic workers:** use superpowers:executing-plans to implement this task by task.

**Goal:** a panel that drops from the menu bar item answers "can I keep going?", and the edge rail becomes optional.

**Architecture:** decisions (sentence, chart, history, placement) are pure types in `TokenrailCore`. `DropController`
owns one non-activating `NSPanel` at `.popUpMenu` level, whose SwiftUI view morphs one outline. Settings gets its own window.

**Tech stack:** Swift 6, SwiftUI, AppKit, swift-testing. No new dependencies.

**Spec:** `docs/superpowers/specs/2027-01-01-menu-bar-panel-design.md`

## What the tests on this Mac showed

- A panel at `.popUpMenu` level covers the menu bar, can be key, and leaves the front app in front. The neck stays.
- `occlusionState` is false for every status item. An item is hidden when its left edge is left of
  `NSScreen.auxiliaryTopRightArea`. The menu bar itself is hidden when no on-screen window sits at layer 24.

## Changes to the spec, decided while planning

- **The chart shows the limit at risk**, or the shortest one when none is. A weekly limit about to run out is what you need to see.
- **The number under a ring is the source's most urgent limit**, the same rule as the menu bar, so they never disagree.
- **"You have room for now."** replaces "too early to tell" while every limit is under 80%. The latter would show for days
  after each weekly reset.
- **Times are clock times** ("out 21:40", "out Sun"), as in the mock-up. They're also shorter, which a full menu bar needs.
- "Should be fresh again" shows only for 2 hours after the reset. An unused source would otherwise repeat it forever.

## Global constraints

- macOS 14, Apple Silicon, zero warnings, strict concurrency, `ExistentialAny`.
- Every animation goes through `Theme.animation(_:reduceMotion:)`. Labels for numbers come from `AppModel.shown`.
- A limit is never shown without its `certainty`. Files go through `SecureFile`.

## Review focus

1. Hidden menu bar item (crowded bar, full screen): ⌃⌥T still opens the panel, warnings become notifications.
2. Reset times that wobble by seconds don't start a new history. A new window does.
3. Clock times across midnight and in 12-hour regions.
4. A settings file from 1.2 loads with the rail off, alerts kept, and the one-time line pending.
5. A source that is loading or failed next to one at risk: the sentence is about the risk, and never says all is fine.

## Tasks

- [ ] **1. Clock text and the sentence.** `Format.clock(_:now:calendar:locale:)`, `Format.shortClock`, `QuotaUsage.endedAt`,
  `Headline.make(_:currency:period:now:calendar:locale:)` → `text`, `detail`, `sourceID`, `isWarning`. `MenuBarSummary` uses
  the short clock. Tests: one per row of the sentence table, room for others, midnight, 12-hour.
- [ ] **2. History and chart.** `LimitTrail.record(_:now:)`, `.points(source:quota:)`, load and save, 200 per window.
  `LimitChart.make(_:points:now:)` → `start`, `end`, `measured`, `projected`, `runsOutAt`, `level(at:)`.
  `TrackerReading.chartedQuota(now:)`. Tests: wobble, new window, thinning, a minimum's gap, levels, used up.
- [ ] **3. Placement.** `DropLayout.make(item:screen:barHeight:notchRight:barVisible:bodyWidth:)` → `bodyX`, `neck`. Tests:
  centred, right edge, hidden, no notch.
- [ ] **4. Preferences.** `showsRail = false`, `alertStyle: drop | notification | off`, `showsMoveNotice`. Tests: 1.2 files, fresh install.
- [ ] **5. Settings window.** `SettingsWindow` hosts `SettingsSheet`; the rail's own sheet, key handling and layout for it go.
- [ ] **6. The panel.** `DropShape`, `DropView` and parts, `DropController`; status item click, right-click menu, ⌃⌥T, Escape,
  click outside. `GlanceView` goes. Snapshots of every state.
- [ ] **7. The warning.** `Notifier` hands alerts to the drop when the item is visible, otherwise notifies.
- [ ] **8. Docs and checks.** README, ARCHITECTURE, SECURITY, CLAUDE.md, pictures, version 1.3.0, a review of the whole
  branch, then a try-out build on this Mac.
