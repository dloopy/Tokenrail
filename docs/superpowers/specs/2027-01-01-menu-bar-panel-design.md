# The menu bar panel (1.3.0)

## Why

The rail opens after 0.09 s at the right edge, where scroll bars and window borders are. It floats over every
app and can't be turned off, and it mostly repeats what the menu bar menu shows. It gets in the way of work.

**Rule for everything below: nothing is on screen until you ask for it, or until it matters.**

## Goals

- One click or ⌃⌥T from anywhere answers "can I keep going?" in one sentence.
- The screen edge belongs to the user again.
- It warns once, early enough to act on, and then gets out of the way.

Not goals: new data sources, a notch interface, a desktop widget, Afterimage (its scoreboard could live here later).

It has failed if the panel opens when nobody asked, if a number looks surer than it is, or if opening it feels slow.

## Approaches

| | Gives | Costs |
| --- | --- | --- |
| **A. Own panel that hangs from the menu bar item (chosen)** | The liquid character, one place for everything, full control of motion and keyboard | We draw it, place it and close it ourselves |
| B. Improve the current system menu | Least work, native closing and keyboard | No chart to slide along, no morphing, no warning drop; menus redraw poorly while open |
| C. SwiftUI `MenuBarExtra` window | Little code | No access to the item's position, shape or opening, so no drop |

The mock-up of A was approved on 1 January 2027.

## What you see

**Menu bar item.** As today: a ring and the number of the limit most likely to stop you. Dashed ring for `~0%` and `—`.

**Panel**, 348 pt wide, from top to bottom:

1. **A sentence**, and one line under it.
2. **A ring per source**, up to five. Outer ring: the shortest limit. Inner ring: the weekly one. Opens on the source
   the sentence is about. A source without plan limits keeps its budget ring, labelled with money.
3. **The chosen source.** A chart of its shortest limit from the window's start to its reset: what was read, now, and
   the projection. Slide along it, or use the arrow keys, for the level at any time. Its other limits follow as bars.
4. **Where it went**: the top three projects and the rest, for the period chosen in Settings.
5. **Settings…** and the shortcut. Right-click on the item: Refresh Now, Show Rail (if it's on), Settings…, Quit.

**The sentence**, first match wins:

| When | Sentence | Line under it |
| --- | --- | --- |
| A limit is used up | Claude is used up until 22:30. | Who still has room |
| One runs out before its reset | Claude runs out around 21:40. | How long before the reset, and who has room |
| No source has a known level | No current reading from Claude. | Why, and when it comes back |
| The last used source is `~0%` | Claude should be fresh again. | When it was due, and what confirms it |
| Every known limit is forecast to last | Nothing runs out before it resets. | The tightest limit |
| Limits are known, but it's too early to forecast | It's too early to tell how long this lasts. | The tightest limit |
| No plan limits at all | €6.10 spent today. | Against the typical day |

If some sources are unknown, the line under it names them. "Nothing runs out" is never said about a limit without a reading.

**The warning drop.** When a limit will run out early or is nearly gone, the sentence drops from the bar for 5 s, once
for each of the two per window, with the same rules as today's alerts. Hovering keeps it there, clicking opens the panel. It never takes
focus. In a full-screen app, where the bar is hidden, it's a macOS notification instead, as when nobody is at the Mac. Resets stay notifications.

## Motion

- Opens as one outline: a neck in the bar, a body below. Height 0.34 s, width 0.19 s, no bounce. Text fades in over
  0.16 s. Closes in 0.2 s. Every movement can be reversed halfway.
- Rings and bars move only when a number changes, not on each opening.
- Reduce Motion: a plain fade. All of it goes through `Theme.animation`.

## Settings

- **Settings gets its own window**, as it now lives inside the rail. Same content, same Save button.
- **Edge rail**: new switch, **off** for everyone, including people who update. The first time the panel opens after
  updating, one line says where the rail went. "Tuck into the edge" shows only when the rail is on.
- **Limit alerts** becomes a choice: Drop from the menu bar, Notification, Off. Existing choices carry over (on → drop).
- With the rail off, its panel, its pointer tracking and its polling aren't created at all.

## How it's built

- `TokenrailCore`, pure and tested: `Headline` (the sentence table), `LimitChart` (points, projection, the level at a
  time), `LimitTrail` (readings of the current windows, kept in `limit-trail.json` through `SecureFile`; a window's
  points are dropped when it ends, at most 200 each), `DropLayout` (outline and placement, shared by drawing and clicks).
- `Tokenrail`: `DropController` (panel, open and close, the warning), `DropPanelView` and its parts, `SettingsWindow`.
  `GlanceView` and the system menu go. `EdgeController` stays, started only when wanted.
- The chart joins only real readings, starting from zero at the window's start. It uses the same average-pace
  forecast as the menu bar, so the two never disagree.
- Placement comes from the status item's window. If the item is hidden (crowded bar behind the notch), ⌃⌥T opens the
  panel at the top right.
- The neck needs a window above the menu bar. That's tried first. If macOS doesn't allow it cleanly, the body hangs
  straight from the bar and nothing else changes.

## Checks

- Unit tests for every row of the sentence table, the chart's levels, the trail's limits and the placement at the
  screen's edges, beside the notch and on a second display.
- `--snapshot` pictures for each state, light and dark bar, one to five sources.
- By hand: open and close mid-movement, Escape, click outside, ⌃⌥T over a full-screen app, VoiceOver, Reduce Motion,
  and idle CPU no higher than 1.2.1.

## Changed after the first version

From an independent review and a second opinion on the design, all agreed by Dani:

- The warning has a second line with who has room.
- The ring, its number and the chart show the same limit. Click another limit to chart it, in place.
- **Where it went** belongs to the chosen source and the chart's stretch of time, not to the period in Settings. Pointing
  at the chart narrows it to half an hour, or a day on a weekly limit.
- **A table instead of the rings** (1.4.0). Two rings in one another never said which was which. Now there's a row per
  source and a column per window, with the level, a bar, and when it resets or runs out. Picking a cell charts it, in
  one fixed place under the table. Also tried: a single ring per source, which hides a limit, and a card per source with
  two named bars, where the bars don't line up between sources. The panel is 360 pt wide to make room.
- Settings has no Save button. Usage data, budgets and rates moved to an Advanced tab.

## Left to the builder

Exact spacing, the wording of the line under each sentence, and file boundaries inside `UI/`.
