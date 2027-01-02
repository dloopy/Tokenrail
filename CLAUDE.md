# Tokenrail: Claude Code memory (the folder is still called Mac-widget)

macOS menu bar app: will my AI plan last until it resets? A panel drops from its item; the edge rail is optional
and off by default. See README.md.

## Build & Test

```bash
swift build                                   # debug
swift test                                    # swift-testing suites: TokenrailCoreTests, TokenrailTests (AppModel, keyboard)
scripts/build-app.sh [--install]              # release .app (hardened runtime, ad-hoc signed)
scripts/package.sh                            # build + zip + checksum; releases: docs/RELEASING.md
.build/debug/Tokenrail --snapshot /tmp/snap   # offscreen PNGs of every UI state (use for visual checks)
.build/release/Tokenrail --diagnose           # index real local logs, print totals and project names
Tokenrail --claude-statusline install|uninstall|status   # Claude plan-limit tap in ~/.claude/settings.json
```

## Architecture

- `TokenrailCore`: pure domain layer, no AppKit/SwiftUI. All logic that can be tested lives here.
- `Tokenrail`: AppKit/SwiftUI shell. `AppModel` (@MainActor @Observable) is the single source of truth.
- `DropController` owns the panel, `EdgeController` the optional rail (`RailLayout` is its shared geometry).
- Details: docs/ARCHITECTURE.md. Threat model: SECURITY.md.

## Conventions

- Swift 6 language mode, strict concurrency, `ExistentialAny`. Zero warnings.
- The core type is `Preferences`. Don't name anything `Settings`, which collides with SwiftUI's `Settings` scene.
- User-facing strings say "Settings". Secrets live only in Keychain (`SecretStore`), never in `Preferences`.
- Every animation goes through `Theme.animation(_:reduceMotion:)`.

## Known Traps

- macOS hides menu bar items behind the notch without saying so (`occlusionState` is no help): `DropLayout` compares
  positions. A menu bar is often nearly full, so keep the item's text short.
- On a notch Mac the menu bar's window (layer 24) stays "on screen" in a full-screen app. Its items (layer 25) don't.
- Once `ignoresMouseEvents` has been set, a window catches clicks on its clear parts too: see `letClicksThrough`.
- `.animation(_, value:)` would also take over the outline's spring. `DropView` fades with `.animation(_:body:)`.
- To try a build without touching the real data, set `CFFIXED_USER_HOME` and turn `launchAtLogin` off in its settings.
- Lowercase a limit's name only through `QuotaUsage.phrase`: some are model names.
- `ImageRenderer` can't draw scroll views, text fields, menus or keyboard focus. Snapshots of Settings use a real window out
  of sight (`SnapshotMode.window`), which thinks it has the keyboard. Look at those pictures after changing a control.
- With "Keyboard navigation" on in macOS, a window's first control has the focus from the start, and clicks don't take it.
  The system's ring is off everywhere: put `.focusRing(radius:)` on every new control (on it, not in its button style).
- `screencapture` from the terminal returns black without Screen Recording permission. Use `--snapshot`.
- Ad-hoc re-signing changes the code signature, so macOS re-prompts for Keychain access after each rebuild.
- Claude Code logs repeat usage per streamed block: always dedupe by `message.id|requestId`.
- A plan limit is only as fresh as its last report. Never show one without its `certainty` (`percentText`, not
  `Format.percent(used)`), and never treat `.unknown` as 0%.
- Orca runs Claude Code headless, so the status line tap stays silent there. `OrcaReadings` covers it, from an
  undocumented file: anything unexpected must be ignored, not guessed.
- Labels for numbers come from `AppModel.shown`, not `settings`, which may be ahead of them.
- Settings apply while you type (`AppModel.applyDraft`), so anything in `onSettingsApplied` runs often: act only on
  what changed between `old` and `new`.
- An `ActivitySlice` is a whole quarter hour. Pass `now` to `ReadingBuilder.projects(of:in:now:)`, or the latest use is lost.
- Codex `cached_input_tokens` ⊂ `input_tokens`. Anthropic analytics `amount` is in **cents**, OpenAI's in dollars.
- Antigravity reports **quota fractions, not money or tokens**, and proto3 JSON drops zeros: a missing
  `remainingFraction` next to a `resetTime` means 0 left. Quota readings stay out of money totals.
- A cell of the panel's table has about 94 pt for its text: try "44%+", "100%", "out 21:40" and a 12-hour clock
  (`panel-12-hour`, `panel-minimum`, `panel-out` in the snapshots) after any change there.
- The card's height comes from `DetailCard.height(for:shown:)` (rows + context line); `RailLayout.cardHeight` follows it.
- Codex writes `*.jsonl.zst` now (decoded via vendored `CZstd`). Its `rate_limits` ride on token_count
  refreshes that repeat totals: parse limits before the dedupe check.
- Live budgets default to the typical active day (`autoBudget`). Only fixed budgets turn a ring "over".
- Changing what `LogUsageStore` indexes means bumping `State.version` (rebuilds from logs, 20 s to 2 min).
- Never stat project folders to name them: it triggers a Documents permission prompt. `ProjectNaming` is text-only.
- `URLSession` repeats custom headers across redirects. Every session needs a `RedirectRefuser` delegate.
- `SecureFile.write` forces its folder to 0700: only for Tokenrail's own folder. Elsewhere use `SecureFile.replace`.
- `UNUserNotificationCenter` crashes outside an app bundle. `Notifier` guards for it; keep the guard.
- `--claude-statusline-tap` runs on every Claude status line refresh: keep it before `NSApplication`, silent, fast.
  Never reformat `~/.claude/settings.json`; `StatusLineInstaller` edits only the `statusLine` span.
