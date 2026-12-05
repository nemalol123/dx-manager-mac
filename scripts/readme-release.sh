#!/usr/bin/env bash
# Points the download link of README.md at a release.
#   stable tag (v3.0.0):          /releases/latest
#   pre-release tag (v3.1.0-rc1): the tag itself, but only while no stable release exists (STABLE=1 keeps /releases/latest)
# Usage: [REPO=owner/name] [STABLE=1] scripts/readme-release.sh <tag>
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?usage: scripts/readme-release.sh <tag>}"; REPO="${REPO:-nemalol123/dx-manager-mac}"; VERSION="${TAG#v}"
if [[ "$TAG" == *-* ]]; then
  [[ "${STABLE:-}" == 1 ]] && { echo "a stable release exists: README keeps /releases/latest"; exit 0; }
  URL="https://github.com/$REPO/releases/tag/$TAG"
else
  URL="https://github.com/$REPO/releases/latest"
fi
LINE="**[DX Manager $VERSION]($URL)**"
DL="$LINE" perl -pi -e 's{^\*\*\[DX Manager [^\]]*\]\([^)]*\)\*\*}{$ENV{DL}}' README.md
grep -qF "$LINE" README.md || { echo "download line not found in README.md"; exit 1; }
echo "README: $LINE"
