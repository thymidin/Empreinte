#!/bin/bash
# Removes everything install.sh added. sudo asks for the password again.
set -euo pipefail
umask 022
RULES="${ROOT:-}/etc/pam.d/sudo_local"
[ "$(id -u)" -eq 0 ] || { echo "Run with: sudo bash \"$0\"" >&2; exit 1; }

# The rule goes first: it must never name a missing module.
if [ -f "$RULES" ]; then
    grep -v pam_empreinte "$RULES" > "$RULES.empreinte" || true
    chown root:wheel "$RULES.empreinte" && chmod 0444 "$RULES.empreinte" && mv -f "$RULES.empreinte" "$RULES"
fi
rm -rf "${ROOT:-}/usr/local/libexec/empreinte" "${ROOT:-}/Library/Application Support/Empreinte"
echo "OK"
