#!/bin/bash
# Lets sudo accept your fingers. Run by the app as root, or: sudo bash install.sh
# Run it again after adding or deleting a finger.
set -euo pipefail
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
READER="$HERE/../reader"
TOOLS="${ROOT:-}/usr/local/libexec/empreinte"
STORE="${ROOT:-}/Library/Application Support/Empreinte"
RULES="${ROOT:-}/etc/pam.d/sudo_local"

[ "$(id -u)" -eq 0 ] || { echo "Run with: sudo bash \"$0\"" >&2; exit 1; }
WHO="${SUDO_USER:-$(stat -f %Su /dev/console)}"
[[ "$WHO" =~ ^[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] && [ "$WHO" != root ] || { echo "No user." >&2; exit 1; }
USER_HOME="${USER_HOME:-$(dscl . -read "/Users/$WHO" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')}"
FINGERS="$USER_HOME/Library/Application Support/Empreinte/fingers/$WHO.json"
[ -f "$FINGERS" ] && [ ! -L "$FINGERS" ] || { echo "No finger enrolled." >&2; exit 1; }

# Whoever can write to the folder above could swap the module that sudo loads as root.
PARENT="$(dirname "$TOOLS")"
mkdir -p "$PARENT"
[ -z "$(find "$PARENT" "$(dirname "$PARENT")" -maxdepth 0 \( ! -user root -o -perm -020 -o -perm -002 \))" ] ||
    { echo "$PARENT must belong to root only." >&2; exit 1; }
install -d -o root -g wheel -m 0755 "$TOOLS"
install -d -o root -g wheel -m 0700 "$STORE"
install -o root -g wheel -m 0755 "$READER/fp_tool" "$READER/libfprint-2.2.dylib" "$TOOLS/"
install -o root -g wheel -m 0600 "$FINGERS" "$STORE/$WHO.json"
# Identifiers only, so that the app can tell when this copy is out of date.
sed -n 's/^.*"id": *"\([A-Za-z0-9-]*\)".*$/\1/p' "$FINGERS" > "$TOOLS/fingers.txt.new"
chmod 0644 "$TOOLS/fingers.txt.new" && mv -f "$TOOLS/fingers.txt.new" "$TOOLS/fingers.txt"

# Files taken from a downloaded app keep its quarantine, and macOS could then refuse to load them.
xattr -c "$TOOLS"/* 2>/dev/null || true

# The module goes in before the rule that names it.
install -o root -g wheel -m 0755 "$HERE/pam_empreinte.so" "$TOOLS/"
xattr -c "$TOOLS/pam_empreinte.so" 2>/dev/null || true
NEW="$RULES.empreinte"
{
    # First, so that the finger is asked for before anything else. Glance's own line would ask a second time.
    echo "auth       sufficient     /usr/local/libexec/empreinte/pam_empreinte.so 10"
    [ ! -f "$RULES" ] || grep -v -e pam_empreinte -e pam_cvfp "$RULES" || true
} > "$NEW"
[ ! -f "$RULES" ] || grep -q pam_empreinte "$RULES" || cp -p "$RULES" "$RULES.before-empreinte"
chown root:wheel "$NEW" && chmod 0444 "$NEW" && mv -f "$NEW" "$RULES"
echo "OK: $(wc -l < "$TOOLS/fingers.txt" | tr -d ' ') finger(s) for $WHO"
