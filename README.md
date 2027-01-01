# Tokenrail

**Will my AI plan last until it resets, and what is eating it?** Tokenrail answers that from your menu
bar and the edge of your screen.

It's a liquid black rail welded to the right edge of your Mac, with one budget ring per model.
Touch the edge and the rail flows out. Hover a ring and a card grows out of the slab
with what you've spent and what's left. Move away and everything tucks back into a hairline.

<p align="center">
  <img src="docs/images/rail-card.png" width="360" alt="Rail with the Claude card extruded">
  <img src="docs/images/settings-costs.png" width="360" alt="Token costs sheet">
</p>

<p align="center">
  <img src="docs/images/live-models-7d.png" width="360" alt="Live mode: Claude Code over 7 days, split by model, against a typical week">
  <img src="docs/images/live-top.png" width="360" alt="Live mode: Codex card with plan limits and models">
</p>

<p align="center">
  <img src="docs/images/menu-dark.png" width="300" alt="Menu bar summary: limits with their pace, and spend per project">
</p>

## Features

- **Always in sight.** The menu bar ring fills to the plan limit most likely to stop you, with its number
  beside it (`72% · out in 1h 10m`: at this pace it runs out before it resets). Click it for every limit and
  where your spend went. Without plan limits it shows what you've spent.
- **Pace, not just percent.** "On pace for 60% by reset" or "Runs out in 1h 10m, resets in 2h": each limit
  is projected at your average rate since its window opened. Nothing is claimed in the first 10% of a window.
- **Honest about old readings.** Tools only report limits while they run. If you've used one well after its last
  reading (20 minutes or more), you see `44%+` (at least that much) or `—` (unknown), never an old number posing as today's.
  Once a limit's reset time passes you see `~0%` until someone reads it again, as you may have used it on another device.
- **Alerts that stay quiet.** A notification when a limit will run out before it resets, when it's nearly
  gone, and when one you'd almost used up starts over. Each fires once per window, and never for a limit
  that will last anyway.
- **Where it went.** Claude Code and Codex spend per project folder, including tools that run agents in the
  background.
- **Edge-native.** No Dock icon and no window to manage. The rail sleeps as three hairline meters on the
  screen edge and wakes on touch (with a 90 ms dwell, so a quick pass doesn't trigger it). It floats over
  every Space and full-screen app and never takes focus from what you're doing.
- **Liquid geometry.** The rail, its concave fillets and the extruding card are a single animatable path.
  The outline itself morphs (it isn't a crossfade): the card swells from a droplet, slides between rings,
  and stretches the rail when it opens near the ends.
- **Microinteractions.** Rings fill in a stagger with a glowing tip, and a white overflow lap appears when
  you're over budget. Numbers roll with `numericText`. The Claude mark spins while hovered. Force Touch
  haptics tick as you move between rings and confirm a pin or a save. The gear turns as the settings
  sheet unfolds from it.
- **Three data modes.**
  - **Demo:** deterministic sample data. With the defaults it reproduces the reference design exactly
    (€0.58 / €2.44 / €2.60).
  - **Manual:** your typical daily token mix multiplied by each model's rates.
  - **Live feed:**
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
- **Numbers that explain themselves.** Each Live card says what its ring measures ("Ring: 13% of a
  typical day", "Ring shows the tightest limit"). Without a budget of your own, local-log rings compare
  against your **typical active day** over the last 30 days, so a ring reads "a normal day" out of the box
  instead of a few euros of demo budget. A **period chip** in the card header steps through Today, 7 days
  and 30 days.
- **Every model, not just one.** In Live mode each card lists the models behind its ring (Claude Fable,
  Opus, Sonnet… or each Gemini quota) with their spend and a share bar. The card grows to fit, and the
  *Token costs* table shows the same split.
- **Fast.** The first index of ~32 GB of transcripts takes ~28 s on an M1 Pro (longer with more history or a
  busy Mac). After that, each refresh reads only the new bytes (~0.1 s), and reopening the app shows the last
  index straight away while it catches up.
- **Click a ring** to pin its card. **Drag the rail** to slide it along the edge. **⌃⌥T** shows or hides it
  from anywhere.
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

The menu bar ring opens the summary, plus Settings, Refresh Now and Quit. macOS asks once whether Tokenrail
may send notifications; both the menu bar number and the alerts can be turned off in Settings.

### Uninstall

1. In Settings, **Disconnect** Claude plan limits, remove any saved Admin key and turn off **Open at login**.
2. Quit Tokenrail and delete it from Applications.
3. Delete `~/Library/Application Support/Tokenrail`.

## Use

| Do | Get |
| --- | --- |
| Glance at the menu bar | The limit most likely to stop you |
| Click the menu bar ring | Every limit with its pace, and spend per project |
| Push the pointer against the right screen edge | The rail flows out |
| Hover a ring | Its card extrudes: spent, left, the split per model, source, sparkline |
| Click a ring or the pin | The card stays open |
| Drag the rail vertically | It moves along the edge (remembered) |
| Click the gear | Settings: *Sidebar* and *Token costs* |
| ⌃⌥T | Show or hide from anywhere |

### Going live

1. Settings → **Usage data → Live feed**.
2. Under **Sources**, choose **Claude Code** / **Codex CLI** (local), **Antigravity** (local; keep the
   Antigravity app or `agy` running), or **Admin API** (paste an `sk-ant-admin…` or `sk-admin-…` key; it
   goes straight into the Keychain).
3. Optional: rings compare against your typical day by default. To use a fixed amount instead, turn off
   **Budget follows my typical day** under **Token costs → Edit rates and token mix** and set
   **Budget / day**.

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
