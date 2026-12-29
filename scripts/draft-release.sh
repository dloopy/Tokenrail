#!/usr/bin/env bash
# Drafts the GitHub release for the current version from the zip that GitHub
# Actions built for its tag. Nothing is public until you press Publish.
# Usage: scripts/draft-release.sh   (see docs/RELEASING.md)
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
COMMIT="$(git rev-parse "$TAG^{commit}")"

RUN="$(gh run list --workflow build.yml --branch "$TAG" --commit "$COMMIT" --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
if [[ -z "$RUN" ]]; then
  echo "No successful build for $TAG yet. Check: gh run list --workflow build.yml" >&2
  exit 1
fi

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
gh run download "$RUN" --name Tokenrail --dir "$DIR"
(cd "$DIR" && shasum -a 256 -c "Tokenrail-$VERSION.zip.sha256")
# The README tells people to run this check, so it has to pass before they can.
gh attestation verify "$DIR/Tokenrail-$VERSION.zip" --owner dloopy
gh release create "$TAG" "$DIR/Tokenrail-$VERSION.zip" "$DIR/Tokenrail-$VERSION.zip.sha256" \
  --draft --verify-tag --title "Tokenrail $VERSION" --generate-notes
