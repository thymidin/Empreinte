#!/bin/bash
# Lets sudo accept your fingers. Run by the app as root, or: sudo bash install.sh
# Run it again after adding or deleting a finger.
#   install.sh [folder with reader/ and sudo/] [SHA-256 of the programs] [program]
# "program" replaces the programs of an existing installation, and leaves the fingers that sudo accepts alone.
set -euo pipefail
umask 022
RESOURCES="${1:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)}"
CHECKSUMS="${2:-}"
WHAT="${3:-all}"
TOOLS="${ROOT:-}/usr/local/libexec/empreinte"
STORE="${ROOT:-}/Library/Application Support/Empreinte"
RULES="${ROOT:-}/etc/pam.d/sudo_local"

[ "$(id -u)" -eq 0 ] || { echo "Run it with sudo." >&2; exit 1; }
if [ "$WHAT" = program ]; then
    grep -q '^auth.*pam_empreinte' "$RULES" 2>/dev/null && [ -d "$TOOLS" ] || { echo "sudo is not set up." >&2; exit 1; }
fi
if [ "$WHAT" != program ]; then
    WHO="${SUDO_USER:-$(stat -f %Su /dev/console)}"
    [[ "$WHO" =~ ^[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] && [ "$WHO" != root ] || { echo "No user." >&2; exit 1; }
    USER_HOME="${USER_HOME:-$(dscl . -read "/Users/$WHO" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')}"
    FINGERS="$USER_HOME/Library/Application Support/Empreinte/fingers/$WHO.json"
    [ -f "$FINGERS" ] && [ ! -L "$FINGERS" ] || { echo "No finger enrolled." >&2; exit 1; }
fi

# Whoever can write to the folder above could swap the module that sudo loads as root.
PARENT="$(dirname "$TOOLS")"
mkdir -p "$PARENT"
[ -z "$(find "$PARENT" "$(dirname "$PARENT")" -maxdepth 0 \( ! -user root -o -perm -020 -o -perm -002 \))" ] ||
    { echo "$PARENT must belong to root only." >&2; exit 1; }
install -d -o root -g wheel -m 0755 "$TOOLS"
install -d -o root -g wheel -m 0700 "$STORE"

# The app's folder can be written to without being root: check copies that nobody else can change any more.
STAGE="$(mktemp -d "$PARENT/empreinte-new.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
install -o root -g wheel -m 0755 "$RESOURCES/reader/fp_tool" "$RESOURCES/reader/libfprint-2.2.dylib" \
    "$RESOURCES/sudo/pam_empreinte.so" "$STAGE/"
[ -z "$CHECKSUMS" ] || (cd "$STAGE" && printf '%s\n' "$CHECKSUMS" | shasum -a 256 -c >/dev/null 2>&1) ||
    { echo "The app's files were changed: install Empreinte again." >&2; exit 1; }
# Files taken from a downloaded app keep its quarantine, and macOS could then refuse to load them.
xattr -c "$STAGE"/* 2>/dev/null || true
mv -f "$STAGE/libfprint-2.2.dylib" "$STAGE/fp_tool" "$STAGE/pam_empreinte.so" "$TOOLS/"
if [ "$WHAT" = program ]; then echo "OK"; exit 0; fi

install -o root -g wheel -m 0600 "$FINGERS" "$STORE/$WHO.json"
# Identifiers only, so that the app can tell when this copy is out of date.
sed -n 's/^.*"id": *"\([A-Za-z0-9-]*\)".*$/\1/p' "$FINGERS" > "$TOOLS/fingers.txt.new"
chmod 0644 "$TOOLS/fingers.txt.new" && mv -f "$TOOLS/fingers.txt.new" "$TOOLS/fingers.txt"

# The module above is in place before the rule that names it.
NEW="$RULES.empreinte"
{
    # First, so that the finger is asked for before anything else. Glance's own line would ask a second time.
    echo "auth       sufficient     /usr/local/libexec/empreinte/pam_empreinte.so 10"
    [ ! -f "$RULES" ] || grep -v -e pam_empreinte -e pam_cvfp "$RULES" || true
} > "$NEW"
[ ! -f "$RULES" ] || grep -q pam_empreinte "$RULES" || cp -p "$RULES" "$RULES.before-empreinte"
chown root:wheel "$NEW" && chmod 0444 "$NEW" && mv -f "$NEW" "$RULES"
echo "OK: $(wc -l < "$TOOLS/fingers.txt" | tr -d ' ') finger(s) for $WHO"
