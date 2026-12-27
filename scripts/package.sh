#!/bin/bash
# Builds Empreinte.app and zips it for a release, in build/.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 reader/protect_library.py --check
bash build.sh build
APP=build/Empreinte.app

# The version comes from CHANGELOG.md.
VERSION="$(bash scripts/release-notes.sh)"
[ "$("$APP/Contents/MacOS/Empreinte" --version)" = "$VERSION" ] || { echo "error: the app does not have version $VERSION" >&2; exit 1; }

# Without arguments the tool prints its usage and returns 2: enough to know that it starts and finds its library.
STATUS=0
"$APP/Contents/Resources/reader/fp_tool" 2>/dev/null || STATUS=$?
[ "$STATUS" -eq 2 ] || { echo "error: fp_tool does not start ($STATUS)" >&2; exit 1; }

# macOS only gives the Tahoe look to apps built with the macOS 26 SDK or later.
SDK="$(vtool -show-build "$APP/Contents/MacOS/Empreinte" | awk '$1 == "sdk" { print $2; exit }')"
[ "${SDK%%.*}" -ge 26 ] || { echo "error: Xcode 26 or later is needed (SDK $SDK found)" >&2; exit 1; }

cd build
rm -f Empreinte.zip Empreinte.zip.sha256
ditto -c -k --keepParent Empreinte.app Empreinte.zip
shasum -a 256 Empreinte.zip > Empreinte.zip.sha256
cat Empreinte.zip.sha256
