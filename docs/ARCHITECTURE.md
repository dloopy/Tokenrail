# Architecture

```
Sources/
├── CZstd/                    vendored Zstandard decoder (BSD), for Codex's .jsonl.zst logs
├── TokenrailCore/            UI-free domain layer (100% unit-testable)
│   ├── Model/                BrandMark, Preferences, Tracker, TokenCounts/TokenRates, PriceBook,
│   │                         ModelNaming, ProjectNaming, UsagePeriod, PlanLimits/QuotaUsage, TrackerReading +
│   │                         ReadingBuilder, PaceForecast + MenuBarSummary, LimitAlerts, Headline,
│   │                         LimitTrail + LimitChart, DropLayout
│   ├── Sources/              UsageSource implementations
│   │   ├── DemoAndManualSources.swift
│   │   ├── LogLineParser.swift     Claude Code + Codex JSONL → LogUsageEvent
│   │   ├── LogUsageStore.swift     incremental, parallel, persisted log index (actor)
│   │   ├── AdminAPIClients.swift   Anthropic analytics + OpenAI costs/usage
│   │   ├── BilledCache.swift       what the admin APIs answered, and when to ask again
│   │   ├── LimitSources.swift      plan limits from the status line, the logs and Orca
│   │   ├── ClaudeStatusLine.swift  the status line tap and its installer
│   │   ├── Antigravity.swift       loopback language-server discovery + quota client
│   │   └── LiveUsageSource.swift   routes each tracker to its connector
│   └── Support/              Format, WallClock, ISOTimestamp, SecureFile/SettingsStore, SecretStore, Zstd,
│                             SVGPath (path-data parser for the brand marks)
└── Tokenrail/                AppKit + SwiftUI shell
    ├── App/                  main (AppDelegate, status item), DropController (the panel), SettingsWindow,
    │                         EdgePanel + EdgeController (the optional rail),
    │                         Platform (Keychain, login item, hotkey, haptics), Notifier, Snapshot, Diagnostics
    ├── State/AppModel.swift  @Observable, @MainActor single source of truth
    └── UI/                   DropView, DropShape, LimitTableView, LimitChartView, SettingsSheet, Controls;
                              the rail: SidebarView, RailLayout, RailShape, UsageRing, DetailCard
```

## Data flow

```
Preferences ──► UsageSource (demo | manual | live) ──► [trackerID: TrackerOutcome]
                                                        │
                                   ReadingBuilder ◄─────┘   (currency, budget × days)
                                        │
                                   [TrackerReading] ──► DropView / SettingsSheet / SidebarView
```

- `AppModel.refresh()` does nothing while a refresh is running; `reload()` starts over because something
  changed. Refreshes are numbered, and only the latest may publish. `AppModel.shown` holds the preferences the
  current readings were made with, so labels never describe numbers that haven't arrived yet.
- In Live mode the saved index is published first, then the logs are scanned, then Antigravity
  is asked, each publishing when it's done. During the very first index, plan limits already show. The admin APIs run
  in a task of their own, because a Keychain prompt can keep them waiting indefinitely. Earlier outcomes that still answer the same question are carried over.
- A `UsageSample` carries a per-model split (`models`) or per-model plan quotas (`quotas`). In Live mode
  `ReadingBuilder` titles the reading after its source ("Claude Code", "Antigravity") and turns the split
  into `ModelLine`s, merging ids with the same display name. Quota readings drive the ring from their
  tightest quota and are left out of the money totals.
- Budgets: with `Tracker.autoBudget` (the default), local-log trackers in Live mode compare against
  `typicalDailyUSD`, the mean of *active* days over the 30 days before today, scaled to the period
  (`BudgetBasis.typicalDay`). Only fixed budgets can be "over"; beating your typical day is a busy day.
- When a reading has plan limits, the ring shows the tightest one and money moves to the card. If none of them is
  known, the ring is empty and says "—": it never falls back to money, which would look like a level.
- Claude Code's limits only reach the status line. `StatusLineInstaller` wraps `statusLine.command` as
  `i=$(cat); printf … | <tap> & printf … | { <original> }` plus a marker line, editing only that
  value's byte span (a tiny top-level JSON scanner), so the file's order and formatting survive.
  `Tokenrail --claude-statusline-tap` exits before AppKit starts (~15 ms) and writes `PlanLimits` for
  `LiveUsageSource`. The marker carries the original entry in base64, so uninstalling restores its exact bytes.
- Plan limits are only as fresh as the last time a tool reported them, so `LimitSources` combines two kinds:
  *pushed* (status line, Codex logs), which repeat what the tool last saw, and *polled* (Orca's readings), which
  asked the server and win when newer. `PlanLimits.quotas(now:lastActivity:)` then compares each reading with the
  last logged use. No use since: it's `.current`, and a window that ended is `.assumed` ("~0%"), since another
  device may have used it. Used more than 20 minutes after the reading: `.atLeast` ("44%+"). Used after the window ended: `.unknown` ("—"), which is left out of the
  ring, the menu bar and alerts. Readings older than 7 days are ignored.
- `PaceForecast` projects a limit at its average rate since the window opened, with the rate
  measured up to `observedAt` for an old reading, so it doesn't look like slow use. An "at least" reading can show
  that a limit runs out, never that it lasts. `mostUrgent` ranks used up, then running out
  soonest, then highest level; the menu bar and the card's pace line both follow it.
- After each refresh `AppModel.onReadingsUpdated` updates the status item and, in Live mode, feeds
  `LimitAlerts`. That's a pure state machine (at most one alert of each kind per window) saved in
  `limit-alerts.json`, so relaunching doesn't repeat an alert. `Notifier` delivers: a line from the menu bar
  (`DropController.tell`), or a macOS notification for resets, by choice, or when nobody would see the line: the item is
  hidden, the screen is off or locked, or there was no input for 2 minutes. If notifications are off too, the warning
  waits and is tried again after each reading, with new numbers, while it's still true.
- Sources only report the present, so `LimitTrail` remembers the readings of each limit's current window for the
  chart (at most 200 each, in `limit-trail.json`). `LimitChart` joins them from zero at the window's start and adds
  the same average-rate forecast the menu bar uses, so the two never disagree.
- `LimitTable` decides what the panel's table says: a column for the usual window up to a day and one for the usual longer
  one. A limit with another window (a monthly spend limit) gets a line of its own under its source. Of quotas per model
  only the tightest is there; all of them are listed below (`rest(of:besides:)`).
  `LimitTableView` only draws it.
- The limit shown in full is `TrackerReading.shownQuota`: the one you clicked, or else the most urgent. If it can't be
  charted, the panel says why instead.
- Projects for a stretch of time come from `UsageSample.activity`: spend per project in quarter hours, since the start
  of the source's longest limit window, taken from the log index. `ReadingBuilder.projects(of:in:)` adds them up. A
  window rarely starts on a quarter hour, so the slice it starts in counts as a whole.
- An alert names who has room (`LimitAlerts.Alert.alternative`) by the same rule as the panel's sentence
  (`Headline.withRoom`), and only with a percentage if that was read.
- Settings edits `AppModel.draft`. Each change is applied and saved after a pause of 250 ms, and at once when the
  window closes.
- `DetailCard.lines(for:)` decides the card's rows (at most five, the tail folded into "N other models").
  `AppModel.layout(for:)` feeds that count to `RailLayout`, so the slab's outline, the card and the hit
  area all grow together. `RailShape` animates the card's height along with its position.
- Antigravity: `AntigravityLocator` finds the language server (see SECURITY.md) and `AntigravityClient`
  POSTs `GetUserStatus` (Connect JSON), trying HTTP then HTTPS and remembering what answered. Model
  variants such as "(High)" / "(Low)" share an allowance and are folded together. Proto3 JSON omits
  zeros, so a quota with a reset time but no `remainingFraction` is exhausted.
- Admin API results are cached for 10 minutes by `BilledCache` (failures too, so a bad key doesn't hammer the API;
  1 minute for network errors). After a passing problem the last good figures stay up, labelled "last known". The
  APIs report whole UTC days, which `UTCDays` matches to the local period.
  Local logs are re-scanned every 60 s and on wake. Only appended bytes are read.

## The panel

`DropPanel` is a borderless, non-activating `NSPanel` at `.popUpMenu` level, above the menu bar, so that its neck can
cover the status item. It becomes key while open, for Escape and the arrow keys, without bringing the app to the
front. It exists on screen only while something shows.

- `DropShape` is one outline. Only its height opens it: the width follows from that, so the text is never cut off at
  the sides. Opening and closing are springs without bounce, so they can be reversed halfway.
- `Headline` decides the sentence. The order of its cases is the point: never claim more than the readings do.
- `DropLayout` places it. macOS hides items that don't fit behind the notch and doesn't say so, so the item's own
  position is compared with the notch. In a full-screen app the menu bar's items have no windows on screen (the bar itself
  may still report one). Either way there's no
  neck, and the panel opens at the top right.
- The window is larger than the outline, for the shadow. `letClicksThrough` sets `ignoresMouseEvents` around it.
- The warning line never becomes key. It waits while the pointer is on it, and clicking it opens the panel. One that
  comes while the panel is open, and isn't what its sentence says, shows after it closes.
- Content taller than the screen scrolls. `ImageRenderer` can't draw that, so no snapshot shows it.

## The rail

Created only while **Rail on the screen edge** is on, and `EdgeController.stop()` takes all of it down again.


`EdgePanel` is a borderless, non-activating, transparent `NSPanel` (`.floating`, all Spaces, full-screen
auxiliary), as tall as the screen's visible frame and flush with its right edge. It prefers the built-in
display.

`EdgeController` owns all pointer logic. On each mouse event (global and local monitors, plus a 30 Hz poll
only while open) it:

1. converts the pointer to panel coordinates,
2. hit-tests against `RailLayout` (the same geometry the views draw with),
3. sets `ignoresMouseEvents` so that only the visible slab captures clicks,
4. expands after a 90 ms dwell in the edge hot zone, collapses after a 450 ms grace period, and maps the
   hovered cell to a ring.

It never becomes key. Settings has a window of its own.

## The liquid shape

`RailShape` is a polygon whose every corner is `addArc(tangent1End:tangent2End:radius:)`. Concave fillets
(where the slab meets the screen edge and where the card meets the rail) and convex corners come from the
same call. Its six parameters (rail width, top, bottom, card extent, centre and height) form
`animatableData`, so SwiftUI interpolates the outline itself. The card's height grows with its extent, so
it emerges as a droplet. Near the ends, `RailLayout.railSpan(withCardAt:)` stretches the rail so the
fillets never collide with its caps.

## Log index

`LogUsageStore` (an actor) keeps an index of quarter-hour × model × project aggregates plus a byte cursor per file.

- Files are memory-mapped. Lines are found with `memchr`, and a `memmem` marker check runs before any
  JSON parse.
- Files are scanned in parallel (`concurrentPerform`) and merged in a fixed order, so de-duplication is
  deterministic. Claude Code writes one line per streamed block, so events are de-duplicated by a
  64-bit FNV-1a hash of `message.id|requestId`, keeping the highest output count within a scan.
- Prices are looked up by exact model id (dated snapshots included). Fast mode and long prompts cost more, so the
  parser marks those ids `+fast` / `+long`; `ModelNaming` drops the marks for display. Changing what is indexed
  means raising `State.version` (now 3), which rebuilds the index.
- On first sight of a file larger than 8 MB, a timestamp binary search skips everything older than the
  32-day window.
- A message's `cwd` follows `cd`, so `ProjectNaming` walks up it to the directory whose encoded form matches
  Claude Code's session folder: that's where the session started. Codex uses its first `turn_context`.
  Hidden subfolders (worktrees, scratch) fold into the project. It works on text only, because looking at the
  folders would trigger macOS's Documents permission prompt. Projects are told apart by folder name alone, so two folders
  with the same name are added together.
- Partial trailing lines (a CLI mid-write) wait for their newline. Truncated or replaced files are
  detected by size and inode.
- Codex re-emits identical `token_count` events, so usage is counted only when the running total moves.
  Those refreshes still carry fresh `rate_limits`, which are read first: the newest snapshot per kind
  becomes `PlanLimits` (5-hour / weekly windows).
- Codex now writes `rollout-*.jsonl.zst`. Compressed files can't be read from an offset, so their cursor
  stores the decoded offset plus the on-disk size; any growth decodes the file again (frames are
  appended, so the decoded prefix is stable) and parsing resumes at the old offset.
  OpenAI's cached input is a subset of input and is split out.
- The index stores no message content. It is saved as a binary plist with 0600 permissions under
  `~/Library/Application Support/Tokenrail`.

## Testing

`TokenrailTests` covers what `AppModel` does with each settings change. `TokenrailCoreTests` covers pricing and prefix matching, naming, timestamp parsing, periods across time zones,
preference decoding and sanitising, file permissions, demo fidelity to the reference design, API fixture
parsing (cents vs dollars, cached subsets), header and URL hygiene, Antigravity parsing, discovery rules
and protocol fallback, per-model readings, and the indexer: dedupe, incremental
append, partial lines, window pruning, persistence and resume, Codex totals, and the binary-search seek.

`Tokenrail --snapshot <dir>` renders every UI state offscreen with `ImageRenderer`, which gives visual
checks without needing the screen.
