#!/bin/bash
# Prints the release notes of a version, taken from CHANGELOG.md.
# Usage: scripts/release-notes.sh 0.3.0    (no argument: prints the latest version number)
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -eq 0 ]; then
  sed -n 's/^## \[\([0-9][0-9.]*\)\].*/\1/p' CHANGELOG.md | sed -n 1p
  exit
fi

NOTES="$(awk -v v="$1" '
  index($0, "## [" v "]") == 1 { found=1; next }
  found && /^## \[/ { exit }
  found { print }
' CHANGELOG.md)"
if [ -z "$NOTES" ]; then
  echo "No section for $1 in CHANGELOG.md" >&2
  exit 1
fi
cat <<EOF
$NOTES

### Install
macOS 15 or later, Intel or AMD. Unzip and move **Empreinte** to Applications. The app is not notarized by Apple: run \`xattr -dr com.apple.quarantine /Applications/Empreinte.app\` in Terminal before opening it.
EOF
