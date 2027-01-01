# Security model

Tokenrail reads sensitive material: your AI transcripts and, optionally, organisation admin keys. The
design goal is that neither can leak, whether through the app, its files, or its network traffic.

## Secrets

- Admin keys are stored **only in the login Keychain**, and never synced to iCloud. They never go into the settings file, the index, logs, or UI state. The paste
  field is cleared once the key is saved.
- Keys are validated before storage: expected prefix, 24–512 characters, ASCII `[A-Za-z0-9_-]` only.
  This also rules out header injection via CR/LF.
- The UI only ever shows a redacted form (`sk-ant…3f9a`). That form is also saved as the Keychain item's
  comment, so showing it doesn't need the key itself.
- Keys are read from the Keychain right before a request and sent only to the provider that issued
  them, as a header (never in a URL).

## Network

- Only two internet hosts are ever contacted: `api.anthropic.com` and `api.openai.com`, and only when a
  tracker is set to **Admin API**. Demo, Manual and local-log modes make **no network requests**. The
  transport refuses any other host.
- Redirects are never followed, so a response can't send a key or token somewhere else.
- The **Antigravity** source talks only to `127.0.0.1`, to the language server that Antigravity (or the
  `agy` CLI) runs for you:
  - Candidates come from `agy`'s daemon files and from `language_server` processes inside
    `Antigravity.app`. Both must belong to your user account.
  - A port is used only if that same process is verifiably listening on it (checked with `libproc`), so
    the server's CSRF token can't be handed to another program squatting on a port.
  - The token must look like a token (8–128 characters of `[A-Za-z0-9_-]`) before it goes into a header.
    It's held in memory for the request only: never logged, stored or displayed.
  - The transport refuses any host but `127.0.0.1`, bypasses proxies, and accepts the server's
    self-signed certificate for that host only.
- Requests use an ephemeral `URLSession`: no cache, cookies or credential storage, TLS 1.2 or later,
  HTTPS enforced, and 20 s / 40 s timeouts.
- Pagination is capped at 20 pages. API results (including failures) are cached for 10 minutes, or 1 minute
  when the network was down, so a bad key can't cause request storms.
- Error messages are fixed strings. Response bodies are never shown or stored.

## Claude Code status line tap

- Off until you click **Connect** (or run `--claude-statusline install`). It edits only the
  `statusLine.command` entry in `~/.claude/settings.json`: the rest of the file is kept byte for byte, a
  copy is kept in Tokenrail's private folder until you disconnect, permissions and symlinks are kept, and **Disconnect** restores the original entry exactly. If the
  command was edited in the meantime, Tokenrail leaves it alone and says so.
- Your existing command still runs on the same input, inside a brace group. The tap runs in the
  background, prints nothing, gives up after 3 s, and reads at most 1 MB of stdin.
- From the payload it keeps only `rate_limits` numbers (used %, reset time). It never stores the model,
  paths, session ids or anything else, and it writes to `claude-plan-limits.json` (0600) in Tokenrail's
  support folder. Snapshots older than 7 days are ignored.
- The path inside the command is single-quoted and refused if it isn't absolute or contains quotes or
  control characters.

## Orca's readings

- If Orca is installed, Tokenrail reads `~/Library/Application Support/orca/orca-usage-readings.json`: percentages
  and times of your Claude and Codex limits, for the default account on this Mac. It's opened read-only, capped at
  1 MB, and ignored if anything in it is out of range or in an unknown version. Nothing else of Orca's is read, and
  Tokenrail never uses Claude Code's or Orca's sign-in.

## Local data

- Transcripts are opened read-only and memory-mapped. Only numeric usage fields, model ids, timestamps
  and working directories are extracted. Directories become project folder names; the folders themselves are
  never opened. The index also remembers log file paths and each Codex session's directory so it can
  resume reading. Message content is never retained or written anywhere.
- Symlinks inside the log folders are skipped (the two folders themselves may be links). Only regular `*.jsonl` and `*.jsonl.zst` files under the two CLI directories are read.
- Settings and the index live in `~/Library/Application Support/Tokenrail` (directory 0700, files 0600,
  enforced on every write) and are written atomically. A corrupt settings file is moved aside and never partially trusted.
  Every loaded value is sanitised: finite numbers, bounded ranges, unique ids, valid connectors.

- `limit-trail.json` (0600) holds the levels of your current plan limits over time, for the chart. A limit's readings
  are dropped when it resets.
- `limit-alerts.json` (0600) holds limit names, levels and reset times. Notifications are local, and their text
  contains only a tool name, a limit and times, never project names.
- To tell whether anyone would see a warning, Tokenrail asks macOS if the screen is on and unlocked and how long ago
  the last input was. It never sees the input itself, and keeps none of this.

## Process

- Swift 6 strict concurrency (data-race safety checked at compile time).
- Hardened runtime and no entitlements requested. The build is ad-hoc signed for local use. Because each
  rebuild changes the signature, macOS may ask once to let the new build read the Keychain item.
- No analytics, telemetry or auto-update. The only third-party code is the decompression half of
  Zstandard 1.6.0 (BSD), vendored unmodified in `Sources/CZstd` from the official release (SHA-256 recorded
  in its README) to read Codex's compressed logs. Decoded output is capped at 1 GiB per file, and corrupt
  input is rejected.

## Releases

- Release zips are normally built by GitHub Actions from a tagged commit, with actions pinned to exact commits, and
  carry a build attestation: `gh attestation verify Tokenrail-*.zip --owner dloopy`.
- If GitHub Actions isn't available, a release may be built on the maintainer's Mac instead. It has no attestation, and
  its release notes say so. If you need that proof, build the tag from source.
- They're ad-hoc signed and **not notarized**, so Apple hasn't scanned them and macOS warns on first launch.
  The signature shows the app is intact, not who made it. An attestation, when there is one, shows where it came from.

## Known limits

- The app isn't sandboxed: it has to read `~/.claude` and `~/.codex`, which the sandbox blocks.
- Like any app, it can't protect its data from other malware already running as your user.
- Logs are memory-mapped. If another program cuts a log short in the instant it's being read, macOS stops
  Tokenrail. No data is lost; open it again.
- Admin keys are powerful. Add one only if you need billed amounts, and revoke it at the provider if you stop
  using Tokenrail.

## Reporting

Please don't open a public issue. Use **Security → Report a vulnerability** on the GitHub repository.
