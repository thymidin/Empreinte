#!/bin/bash
# Compile Empreinte sur ce Mac et l'installe dans Applications.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APPS="${APPS_DIR:-/Applications}"
LOG="$HOME/Desktop/empreinte-log.txt"
WORK=""
stop() { echo; echo "ARRÊT : $1"; echo "Journal : $LOG"; exit 1; }
trap '[ -n "$WORK" ] && rm -rf "$WORK"' EXIT
[ "$(id -u)" -ne 0 ] || { echo "À lancer sans sudo."; exit 1; }
: > "$LOG" || exit 1
xcrun --show-sdk-path >>"$LOG" 2>&1 || stop "Il manque les outils d'Apple. Lance « xcode-select --install », puis recommence."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/empreinte.XXXXXX")" || exit 1

echo "1/2  Compilation (1 à 2 minutes)..."
{ sw_vers; xcrun swiftc --version; } >>"$LOG" 2>&1
if ! bash "$HERE/build.sh" "$WORK" >>"$LOG" 2>&1; then
    echo; grep -m 8 'error:' "$LOG"
    stop "La compilation a échoué. Rien n'a été installé."
fi

echo "2/2  Installation..."
quit() { osascript -e "if application id \"$1\" is running then tell application id \"$1\" to quit" >/dev/null 2>&1; }
if [ -d "$APPS/Glance.app" ]; then
    echo
    echo "Glance et Empreinte utilisent le même lecteur : un seul des deux peut tourner."
    printf "Mettre Glance à la corbeille ? [o/N] "
    answer=""; read -r answer </dev/tty 2>/dev/null || true
    quit com.sukrutmannari.glance; sleep 2
    case "$answer" in
        [oOyY]*)
            mv "$APPS/Glance.app" "$HOME/.Trash/Glance $(date +%H.%M.%S).app" 2>>"$LOG" ||
                echo "Impossible de déplacer Glance : mets-le toi-même à la corbeille." ;;
        *) echo "Glance est fermé mais reste installé. Désactive son ouverture automatique, sinon il reviendra." ;;
    esac
    echo
fi
quit io.github.thymidin.empreinte; sleep 1
OLD="$WORK/ancienne.app"
if [ -d "$APPS/Empreinte.app" ]; then mv "$APPS/Empreinte.app" "$OLD" 2>>"$LOG" || stop "Impossible de remplacer l'ancienne version."; fi
if ! cp -R "$WORK/Empreinte.app" "$APPS/" 2>>"$LOG"; then
    rm -rf "$APPS/Empreinte.app"; [ -d "$OLD" ] && mv "$OLD" "$APPS/Empreinte.app"
    stop "Impossible d'écrire dans Applications."
fi
open "$APPS/Empreinte.app" || stop "L'app est installée mais ne s'ouvre pas."
echo "C'est installé. Suis les étapes dans la fenêtre d'Empreinte."
exit 0
