# Security model

Tokenrail reads sensitive material: your AI transcripts and, optionally, organisation admin keys. The
design goal is that neither can leak, whether through the app, its files, or its network traffic.

## Secrets

- Admin keys are stored **only in the login Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  never synchronised). They never go into the settings file, the index, logs, or UI state. The paste
  field is cleared right after a save.
- Keys are validated before storage: expected prefix, 24–512 characters, ASCII `[A-Za-z0-9_-]` only.
  This also rules out header injection via CR/LF.
- The UI only ever shows a redacted form (`sk-ant…3f9a`).
- Keys are read from the Keychain right before a request and sent only to the provider that issued
  them, as a header (never in a URL).

## Network

- Only two hosts are ever contacted: `api.anthropic.com` and `api.openai.com`, and only when a tracker
  is set to **Admin API**. Demo, Manual and local-log modes make **no network requests**.
- Requests use an ephemeral `URLSession`: no cache, cookies or credential storage, TLS 1.2 or later,
  HTTPS enforced, and 20 s / 40 s timeouts.
- Pagination is capped at 20 pages. API results (including failures) are cached for 10 minutes, so a
  bad key can't cause request storms.
- Error messages are fixed strings. Response bodies are never shown or stored.

## Local data

- Transcripts are opened read-only and memory-mapped. Only numeric usage fields, model ids and timestamps
  are extracted, and message content is never retained or written anywhere.
- Symlinks are skipped. Only regular `*.jsonl` files under the two CLI directories are read.
- Settings and the index live in `~/Library/Application Support/Tokenrail` (directory 0700, files 0600)
  and are written atomically. A corrupt settings file is moved aside and never partially trusted.
  Every loaded value is sanitised: finite numbers, bounded ranges, unique ids, valid connectors.

## Process

- Swift 6 strict concurrency (data-race safety checked at compile time).
- Hardened runtime and no entitlements requested. The build is ad-hoc signed for local use. Because each
  rebuild changes the signature, macOS may ask once to let the new build read the Keychain item.
- No analytics, telemetry, auto-update or third-party dependencies.

## Reporting

Open a private security advisory on the GitHub repository.
