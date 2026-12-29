#!/usr/bin/env bash
# Drafts the GitHub release for the current version. Nothing is public until
# you press Publish.
# Usage: scripts/draft-release.sh           the zip GitHub Actions built for the tag
#        scripts/draft-release.sh --local   a zip built here, without attestation
# See docs/RELEASING.md.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
COMMIT="$(git rev-parse "$TAG^{commit}")"

if [[ "${1:-}" == "--local" ]]; then
  # The zip has to be what anyone would build from the tag.
  if [[ -n "$(git status --porcelain)" || "$(git rev-parse HEAD)" != "$COMMIT" ]]; then
    echo "Check out $TAG with no uncommitted changes first." >&2
    exit 1
  fi
  swift test
  scripts/package.sh
  gh release create "$TAG" "build/Tokenrail-$VERSION.zip" "build/Tokenrail-$VERSION.zip.sha256" \
    --draft --verify-tag --title "Tokenrail $VERSION" --generate-notes \
    --notes "Built on the maintainer's Mac, so this release has no GitHub build attestation."
  exit 0
fi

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
