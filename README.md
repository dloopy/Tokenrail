# Tokenrail

**Will my AI plan last until it resets, and what is eating it?** Tokenrail answers that from your menu bar.

Nothing else is on your screen until you ask, or until it matters. Click the ring in the menu bar and a panel
drops from it with the answer in one sentence, then every limit, where it's heading and which projects used it.

<p align="center">
  <img src="docs/images/panel-risk.png" width="360" alt="The panel: Claude Code runs out before its limit resets, with a chart of the limit and spend per project">
  <img src="docs/images/panel-calm.png" width="360" alt="The panel when nothing is about to run out">
</p>

<p align="center">
  <img src="docs/images/panel-note.png" width="360" alt="The warning that drops from the menu bar for five seconds: what runs out, and who has room">
</p>

<p align="center">
  <img src="docs/images/panel-inspect.png" width="360" alt="Pointing at a moment on the chart: its level then, and the projects of that half hour">
  <img src="docs/images/rail-card.png" width="360" alt="The optional rail on the screen edge">
</p>

## Features

- **Always in sight.** The menu bar ring fills to the plan limit most likely to stop you, with its number
  beside it (`72% · out 21:40`: at this pace it runs out before it resets). Without plan limits it shows what
  you've spent.
- **An answer first.** "Claude Code runs out around 21:40." or "Nothing runs out before it resets.", and who
  still has room. **⌃⌥T** opens it from anywhere, Escape or a click elsewhere closes it.
- **Every limit, by name.** A row per tool, a column for its 5-hour limit and one for its weekly limit: how full it is,
  and when it resets (`↻ 21:40`) or, in orange, when it runs out if that comes first. A dashed bar means nobody has
  read its level: the limit has likely reset, or you've used it since.
- **See where it's heading.** A chart runs from the start of the limit's window to its reset: what was read, now,
  and the rest at your average rate so far. Slide along it, or use the arrow keys, for the level at any time.
  It opens on the limit the sentence is about; click any other in the table to chart that one instead.
  Nothing is projected in the first 10% of a window.
- **Where it went.** The projects under the chart are the chosen tool's, in the chart's own stretch of time. Point at a
  moment and they narrow to that half hour (or that day, on a weekly limit). Claude Code and Codex are counted per
  project folder, including tools that run agents in the background.
- **Honest about old readings.** Tools only report limits while they run. If you've used one well after its last
  reading (20 minutes or more), you see `44%+` (at least that much) or `—` (unknown), never an old number posing as today's.
  Once a limit's reset time passes you see `~0%` until someone reads it again, as you may have used it on another device.
- **Warnings that stay quiet, and help.** When a limit will run out before it resets, or is nearly gone, a warning drops
  from the menu bar for five seconds and says who could take over: "Codex has room · 30% used". It never takes focus,
  and comes at most twice per window: once when a limit is heading to run out, once when it's nearly gone. In a
  full-screen app, or when you're away from the Mac, you get a notification instead. Prefer notifications, or nothing?
  That's a setting.
- **Settings without a Save button.** What you change applies straight away. Budgets, rates and sample data are under
  **Advanced**, where most people never need to look.
- **One liquid shape.** The panel is a single outline with a neck in the menu bar. It swells out of it, and you can
  turn it around halfway.
- **A rail, if you want one.** Turn on **Rail on the screen edge** in Settings and a black rail with a ring per
  model slides out when the pointer touches the right edge. Hover a ring for its card, click to pin it, drag to move
  the rail. It's off by default, and then no part of it runs.
- **Your real usage,** from whichever of these you use:
  - **Claude Code logs** (`~/.claude/projects`) and **Codex logs** (`~/.codex/sessions`, plain or
    zstd-compressed), indexed locally. Costs are API-equivalent at published list prices.
  - **Codex plan limits** (5-hour and weekly), read from the same logs. When they're known, the Codex
    ring shows the tightest one, since that's what actually stops you.
  - **Claude plan limits** (Pro / Max): Claude Code only shares them with your status line, so
    Tokenrail can add a small tap in front of it (Settings → Sources → **Claude plan limits →
    Connect**, or `Tokenrail --claude-statusline install`). Your own status line keeps running unchanged,
    and **Disconnect** restores your settings exactly.
  - **Orca:** if you run your agents in Orca, Claude Code has no status line there. Orca keeps its own local
    record of your Claude and Codex limits, and Tokenrail reads the latest numbers from it. Nothing to set up.
  - **Anthropic Usage & Cost Analytics API** and **OpenAI Costs API**, using Admin keys stored in your
    Keychain. These figures are billed amounts.
  - **Antigravity** plan quotas, read from the Antigravity app or `agy` CLI running on this Mac. The
    Google ring then shows the share of your allowance used, and the card shows the time until it resets.
- **Spend with something to compare it to.** Without plan limits or a budget of your own, local-log rings compare
  against your **typical active day** over the last 30 days.
- **Every model, not just one.** The *Token costs* table in Settings, and the rail's cards, list the
  models behind each ring (Claude Fable, Opus, Sonnet… or each Gemini quota) with their spend.
- **Fast.** The first index of ~32 GB of transcripts takes ~28 s on an M1 Pro (longer with more history or a
  busy Mac). After that, each refresh reads only the new bytes (~0.1 s), and reopening the app shows the last
  index straight away while it catches up.
- Respects **Reduce Motion**, labels every ring for **VoiceOver**, and supports € / $ / £.

## Private by design

- **Your prompts and code stay on your Mac.** Tokenrail reads token counts, model names, times and folder names
  from your local logs. It never stores or sends message content.
- **No account, analytics or auto-update.** It makes no internet requests unless you add an Admin API key, and
  then it contacts only the provider that key belongs to.
- **Keys live in your macOS Keychain**, never in a file.
- **You can check all of this.** The code is here, the only third-party code is Zstandard's decoder, and
  [SECURITY.md](SECURITY.md) lists what the app reads, writes and contacts, along with its limits.

## Install

Requires an Apple Silicon Mac with macOS 14 or later.

### Download

1. Get `Tokenrail-<version>.zip` from [Releases](https://github.com/dloopy/Tokenrail/releases), unzip it and
   drag **Tokenrail** to Applications.
2. Open it. macOS will say it can't verify the app, because it isn't notarized by Apple (that needs a paid
   developer account). Click **Done**.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Tokenrail.
   You only do this once per download.

To check first that GitHub built your download from this source code, use the
[GitHub CLI](https://cli.github.com):

```bash
gh attestation verify Tokenrail-*.zip --owner dloopy
```

If you'd rather not bypass the warning, build it yourself.

### Build from source

Needs Xcode 16+ (Swift 6). Built and tuned on a 14" MacBook Pro M1 Pro running macOS 26.

```bash
scripts/build-app.sh            # → build/Tokenrail.app (release, hardened runtime, ad-hoc signed)
scripts/build-app.sh --install  # also copies it to /Applications and launches it
```

Click the menu bar ring for the panel; right-click it for Refresh Now, Settings and Quit. macOS asks once whether
Tokenrail may send notifications, which it uses for resets and when the menu bar is hidden.

### Uninstall

1. In Settings, **Disconnect** Claude plan limits, remove any saved Admin key and turn off **Open at login**.
2. Quit Tokenrail and delete it from Applications.
3. Delete `~/Library/Application Support/Tokenrail`.

## Use

| Do | Get |
| --- | --- |
| Glance at the menu bar | The limit most likely to stop you |
| Click the menu bar ring, or press ⌃⌥T | The panel: can you keep going, and why |
| Click a limit in the table | Its chart, and the projects since it started |
| Click a tool's name | The limit of that tool most likely to stop you |
| Slide along the chart, or ← → | The level at that time, and the projects around it |
| Escape, or click anywhere else | It closes |
| Right-click the menu bar ring | Refresh Now, Settings, Quit |
| With the rail on: touch the right screen edge | The rail slides out |

If your menu bar is full, macOS hides items behind the notch without saying so. ⌃⌥T then opens the panel at the
top right.

### Going live

Tokenrail starts with sample data, so that you can look around first.

1. In Settings, click **Use my real usage**.
2. Under **Sources**, choose **Claude Code** / **Codex CLI** (local), **Antigravity** (local; keep the
   Antigravity app or `agy` running), or **Admin API** (paste an `sk-ant-admin…` or `sk-admin-…` key; it
   goes straight into the Keychain).
3. Optional: rings compare against your typical day by default. To use a fixed amount instead, turn off
   **Budget follows my typical day** under **Advanced** and set **Budget / day**.

To go back to the sample data, or to type in your usual daily tokens yourself, use **Advanced → Usage data**.

Local-log numbers are *API-equivalent*. If you're on a subscription plan, they show what the same work
would cost at list price, not what you were billed. Antigravity reports a share of your plan's allowance,
not money, so its ring isn't counted in the € total.

## Develop

```bash
swift build                                 # debug build
swift test                                  # parsing, indexing, pricing, pace, alerts, API shapes, security
.build/debug/Tokenrail --snapshot docs/images   # render every UI state offscreen to PNG
.build/release/Tokenrail --diagnose             # index local logs and print per-period totals
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [SECURITY.md](SECURITY.md).

## License

MIT © dloopy

The OpenAI, Claude and Gemini marks are trademarks of OpenAI, Anthropic and Google. They are used
only to identify which service a ring tracks; this project isn't affiliated with or endorsed by them.
The vector path data comes from [Simple Icons](https://simpleicons.org) (CC0 1.0).
