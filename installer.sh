#!/bin/bash
# Builds Empreinte on this Mac and installs it in Applications.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APPS="${APPS_DIR:-/Applications}"
LOG="$HOME/Desktop/empreinte-log.txt"
WORK=""
stop() { echo; echo "STOPPED: $1"; echo "Log: $LOG"; exit 1; }
trap '[ -n "$WORK" ] && rm -rf "$WORK"' EXIT
[ "$(id -u)" -ne 0 ] || { echo "Run it without sudo."; exit 1; }
: > "$LOG" || exit 1
xcrun --show-sdk-path >>"$LOG" 2>&1 || stop "Apple's developer tools are missing. Run 'xcode-select --install', then try again."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/empreinte.XXXXXX")" || exit 1

echo "1/2  Building (1 to 2 minutes)..."
{ sw_vers; xcrun swiftc --version; } >>"$LOG" 2>&1
if ! bash "$HERE/build.sh" "$WORK" >>"$LOG" 2>&1; then
    echo; grep -m 8 'error:' "$LOG"
    stop "The build failed. Nothing was installed."
fi

echo "2/2  Installing..."
quit() { osascript -e "if application id \"$1\" is running then tell application id \"$1\" to quit" >/dev/null 2>&1; }
if [ -d "$APPS/Glance.app" ]; then
    echo
    echo "Glance and Empreinte use the same reader: only one of them can run."
    printf "Move Glance to the Trash? [y/N] "
    answer=""; read -r answer </dev/tty 2>/dev/null || true
    quit com.sukrutmannari.glance; sleep 2
    case "$answer" in
        [oOyY]*)
            mv "$APPS/Glance.app" "$HOME/.Trash/Glance $(date +%H.%M.%S).app" 2>>"$LOG" ||
                echo "Could not move Glance: move it to the Trash yourself." ;;
        *) echo "Glance was closed but is still installed. Turn off its opening at login, or it will come back." ;;
    esac
    echo
fi
quit io.github.thymidin.empreinte; sleep 1
OLD="$WORK/previous.app"
if [ -d "$APPS/Empreinte.app" ]; then mv "$APPS/Empreinte.app" "$OLD" 2>>"$LOG" || stop "Could not replace the previous version."; fi
if ! cp -R "$WORK/Empreinte.app" "$APPS/" 2>>"$LOG"; then
    rm -rf "$APPS/Empreinte.app"; [ -d "$OLD" ] && mv "$OLD" "$APPS/Empreinte.app"
    stop "Could not write to Applications."
fi
open "$APPS/Empreinte.app" || stop "The app is installed but does not open."
echo "Installed. Follow the steps in Empreinte's window."
exit 0
