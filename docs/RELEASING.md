# Releasing

## Going public (once)

1. Decide which email your commits show. Every commit carries its author's email, and anyone can read it
   on a public repo.
2. Settings → General → Danger Zone → **Change visibility → Public**.
3. Settings → Advanced Security: turn on **Private vulnerability reporting** (SECURITY.md points people
   there), **Secret scanning** and **Push protection**.
4. Settings → Rules: protect `main` from force pushes and deletion.

Push only `main` and version tags, never `git push --mirror` or `--all`: some tools keep private snapshots
in local refs.

## Each release

1. Set `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, then commit and push.
2. Tag it: `git tag v1.1.1 && git push origin v1.1.1`. GitHub Actions runs the tests, builds the zip and,
   on a public repo, attests it.
3. When the build is green, run `scripts/draft-release.sh`. It drafts a release with that exact zip.
4. Download the zip from the draft in a browser, install it by following the README, then press **Publish**.

Prefer the zip that Actions built: the attestation only covers that file.

### Without GitHub Actions

When Actions isn't available, put `[skip ci]` in the message of the version commit, tag and push it as above, and run
`scripts/draft-release.sh --local`. It tests, builds and zips the tagged commit on your Mac. Such a release has no
attestation: keep the line in its notes that says so, and name the version in README.md and SECURITY.md.

## Removing the "Open Anyway" step

That needs the Apple Developer Program: sign with a Developer ID certificate, then `xcrun notarytool submit`
and `xcrun stapler staple` before zipping. A stable signature also stops macOS asking for Keychain access
again after each update.
