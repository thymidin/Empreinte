#!/bin/sh
# Replaces Empreinte with a downloaded version once it has quit. The app runs it as:
#   update.sh <process id> <installed app> <new app> [password]
# With "password", the Mac password is on the standard input.
# The password never goes through an argument, a variable or a file.
app="$2"
new="$3"
program=Contents/MacOS/Empreinte
[ -d "$app" ] && [ -d "$new" ] || exit 1

tries=0
while kill -0 "$1" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 150 ] || exit 1
    sleep 0.2
done

xattr -dr com.apple.quarantine "$new" 2>/dev/null
# A version that does not start is never installed.
if "$new/$program" --version </dev/null >/dev/null 2>&1; then
    rm -rf "$app.old"
    if mv "$app" "$app.old" && mv "$new" "$app"; then
        # Only the version that saved the password may delete it, and only the next one can save it as its own. macOS then
        # has nothing left to ask.
        if [ "${4:-}" = password ]; then
            "$app.old/$program" --forget-password </dev/null >/dev/null 2>&1
            "$app/$program" --adopt-password >/dev/null 2>&1
        fi
        rm -rf "$app.old"
    elif [ -d "$app.old" ]; then
        rm -rf "$app"
        mv "$app.old" "$app"
    fi
fi
open "$app"

work="$(dirname "$new")"
case "$(basename "$work")" in Empreinte-update-*) rm -rf "$work" ;; esac
