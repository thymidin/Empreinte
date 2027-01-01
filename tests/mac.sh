#!/bin/bash
# Tries, on a disposable Mac (GitHub Actions), what cannot be tried without macOS: an update that keeps access to the
# keychain, and the windows. Usage: tests/mac.sh <folder for the screenshots>      Needs build/Empreinte.app.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SHOTS="$1"; mkdir -p "$SHOTS"
WORK="$(mktemp -d)"
ID=io.github.thymidin.empreinte
PROGRAM=Contents/MacOS/Empreinte
FAILED=0
check() { if [ "$1" -eq 0 ]; then echo "ok    $2"; else echo "FAIL  $2"; FAILED=1; fi; }
shot() { sleep "${2:-2}"; screencapture -x "$SHOTS/$1.png" || echo "no screenshot"; }

security create-keychain -p test "$WORK/test.keychain-db"
security set-keychain-settings "$WORK/test.keychain-db"
security unlock-keychain -p test "$WORK/test.keychain-db"
security list-keychains -d user -s "$WORK/test.keychain-db"
security default-keychain -d user -s "$WORK/test.keychain-db"

echo "== Update"
APP="$WORK/Applications/Empreinte.app"
NEW="$WORK/Empreinte-update-test/Empreinte.app"
mkdir -p "$(dirname "$APP")" "$(dirname "$NEW")"
cp -R build/Empreinte.app "$APP"; cp -R build/Empreinte.app "$NEW"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 99.0.0" "$NEW/Contents/Info.plist"
codesign --force -s - --options runtime -i "$ID" -r="designated => identifier \"$ID\"" "$NEW"
printf secret | "$APP/$PROGRAM" --adopt-password; check $? "the installed version saves a password"
"$APP/$PROGRAM" --has-password-access; check $? "and can read it without asking"
"$NEW/$PROGRAM" --has-password-access; echo "note  the new version $([ $? -eq 0 ] && echo can || echo cannot) read it yet"
defaults write "$ID" updateMode manual
sleep 3 & printf secret | sh resources/update.sh $! "$APP" "$NEW" password
[ "$("$APP/$PROGRAM" --version)" = 99.0.0 ]; check $? "the update is installed"
"$APP/$PROGRAM" --has-password-access; check $? "it can read the password without asking"
[ ! -e "$APP.old" ] && [ ! -e "$(dirname "$NEW")" ]; check $? "nothing is left behind"
sleep 4; pgrep -f "$APP/$PROGRAM" >/dev/null; check $? "the app is open again"
pkill -f "$APP/$PROGRAM"; sleep 1

echo "== sudo module after an update"
TOOLS=/usr/local/libexec/empreinte
STORE="/Library/Application Support/Empreinte/$USER.json"
FINGERS=~/Library/"Application Support"/Empreinte/fingers
# The password of the account that runs this is unknown: use another administrator, and the app's own code.
SECRET='pass"word\é 1'
sudo sysadminctl -addUser tester -password "$SECRET" -admin 2>/dev/null
dscl . -authonly tester "$SECRET"; check $? "there is an administrator to try with"
FILES=(); for file in app/*.swift; do [ "$file" = app/EmpreinteApp.swift ] || FILES+=("$file"); done
xcrun swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -target x86_64-apple-macosx15.0 -module-name SudoTest -suppress-warnings \
    -o "$APP/Contents/MacOS/sudo-test" tests/sudo/main.swift "${FILES[@]}" build/Embedded.swift
check $? "the test program is built"
mkdir -p "$FINGERS"
printf '{ "profiles": [ {\n "id": "aaaa-1111",\n "name": "Right index",\n "driver": "betterlife347d"\n} ] }\n' > "$FINGERS/$USER.json"
sudo mkdir -p /usr/local/libexec; sudo chown root:wheel /usr/local/libexec; sudo chmod 755 /usr/local/libexec
sudo bash sudo/install.sh "$APP/Contents/Resources"; check $? "sudo is set up"
cat /etc/pam.d/sudo_local
for file in fp_tool pam_empreinte.so; do echo old | sudo tee -a "$TOOLS/$file" >/dev/null; done
sudo cp "$STORE" "$WORK/store-before"
printf wrong | "$APP/Contents/MacOS/sudo-test" tester; [ $? -ne 0 ]; check $? "a wrong password is refused"
printf %s "$SECRET" | "$APP/Contents/MacOS/sudo-test" tester; check $? "the module is updated without any window"
for file in reader/fp_tool reader/libfprint-2.2.dylib sudo/pam_empreinte.so; do
    cmp "$APP/Contents/Resources/$file" "$TOOLS/$(basename "$file")"; check $? "$(basename "$file") is up to date"
done
sudo cmp "$STORE" "$WORK/store-before"; check $? "the fingers for sudo did not change"
ls -la "$TOOLS"; ls /usr/local/libexec
rm "$APP/Contents/MacOS/sudo-test"
cp -R "$APP/Contents/Resources" "$WORK/changed"; echo bad >> "$WORK/changed/reader/fp_tool"
sudo bash sudo/install.sh "$WORK/changed" "$(cd "$TOOLS" && shasum -a 256 fp_tool libfprint-2.2.dylib pam_empreinte.so)" program
[ $? -ne 0 ]; check $? "changed files are refused"
cmp "$APP/Contents/Resources/reader/fp_tool" "$TOOLS/fp_tool"; check $? "and nothing is replaced"

echo "== Window for sudo"
cat > "$WORK/fp_tool" <<'T'
#!/bin/sh
echo '{"event":"listening"}'; sleep 4
echo '{"event":"no_match_scan"}'; sleep 3
echo '{"event":"match"}'; exit 0
T
sudo install -o root -g wheel -m 755 "$WORK/fp_tool" "$TOOLS/"
sudo mv /etc/pam.d/sudo_local "$WORK/" # or the app would put the real tool back
echo "auth sufficient $TOOLS/pam_empreinte.so 10" | sudo tee /etc/pam.d/empreinte-test >/dev/null
echo "account required pam_permit.so" | sudo tee -a /etc/pam.d/empreinte-test >/dev/null
xcrun clang -arch x86_64 tests/pam_driver.c -lpam -o "$WORK/pam_driver"

xcrun swiftc tests/window_id.swift -o "$WORK/window_id"
for LANGUAGE in en fr; do
    defaults write "$ID" AppleLanguages "($LANGUAGE)"
    open "$APP"; shot "window-$LANGUAGE" 6
    # The window for sudo must also appear when the settings are closed.
    osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1
    sudo "$WORK/pam_driver" empreinte-test "$USER" > "$WORK/pam.txt" 2>&1 &
    PAM=$!
    shot "sudo-waiting-$LANGUAGE" 2.5
    screencapture -x -l"$("$WORK/window_id")" "$SHOTS/only-sudo-$LANGUAGE.png"
    shot "sudo-refused-$LANGUAGE" 2
    wait $PAM; check $? "the module accepts the finger ($LANGUAGE)"; cat "$WORK/pam.txt"
    pkill -f "$APP/$PROGRAM"; sleep 1
done
cat ~/Library/Logs/Empreinte/events.log
(cd "$APP/Contents/Resources" && shasum -a 256 reader/fp_tool sudo/pam_empreinte.so)
[ "$(grep -c 'sudo: waiting' ~/Library/Logs/Empreinte/events.log)" -eq 2 ]; check $? "the app was told that sudo waits"
[ "$(grep -c 'sudo: accepted' ~/Library/Logs/Empreinte/events.log)" -eq 2 ]; check $? "and that the finger was accepted"

echo "== Screens"
# A reader that answers: what every window looks like once it works.
cat > "$APP/Contents/Resources/reader/fp_tool" <<'T'
#!/bin/bash
case "$1" in
scan) if [ -e /tmp/empreinte-elan ]; then echo '{"recommended":{"product":"ElanTech press-type fingerprint sensor","driver":"elanpress"}}'
    else echo '{"recommended":{"product":"Blestech Betterlife Fingerprint (347d:0304)","driver":"betterlife347d"}}'; fi ;;
check) echo '{"event":"ready"}' ;;
verify)
    echo '{"event":"listening"}'; sleep "$(cat /tmp/empreinte-delay)"
    echo '{"event":"touch","points":180,"places":21,"turn":4,"finger":1,"sample":3}'
    echo '{"event":"match","id":"aaaa-1111","name":"Right index","driver":"betterlife347d"}' ;;
enroll)
    echo '{"event":"enroll_start","total":20}'
    for i in $(seq 20); do sleep 0.7; echo "{\"event\":\"enroll_progress\",\"stage\":$i,\"total\":20}"; done ;;
esac
T
codesign --force -s - --options runtime -i "$ID" -r="designated => identifier \"$ID\"" "$APP"
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access
    (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags)
    VALUES ('kTCCServiceAccessibility', '$ID', 0, 2, 3, 1, 'UNUSED', 0);"; check $? "Accessibility is allowed"
printf test-password | "$APP/$PROGRAM" --forget-password; printf test-password | "$APP/$PROGRAM" --adopt-password
screen() { # name, seconds, arguments
    open "$APP" --args "${@:3}"; shot "screen-$1" "$2"; pkill -f "$APP/$PROGRAM"; sleep 1
}
defaults write "$ID" AppleLanguages "(en)"
echo 1 > /tmp/empreinte-delay
screen ready 6 -testScreen main
screen advanced 6 -testScreen advanced
screen enroll 11 -testScreen enroll
screen enroll-late 17 -testScreen enroll
screen improve 8 -testScreen improve
defaults write "$ID" suggestsImproving -bool true
screen suggest 6 -testScreen main
defaults delete "$ID" suggestsImproving
cp "$FINGERS/$USER.json" "$WORK/"; sed -i '' 's/betterlife347d/elan/' "$FINGERS/$USER.json"; touch /tmp/empreinte-elan
screen renew 6 -testScreen main
cp "$WORK/$USER.json" "$FINGERS/"; rm /tmp/empreinte-elan
echo 30 > /tmp/empreinte-delay
screen authorize 6 -testScreen authorize
defaults write "$ID" AppleLanguages "(fr)"
mv "$FINGERS/$USER.json" "$WORK/"; defaults delete "$ID" hasBeenSetUp
screen welcome 6
mv "$WORK/$USER.json" "$FINGERS/"

echo "== Finger actions"
echo 3 > /tmp/empreinte-delay
defaults write "$ID" fingerActions -data "$(printf '{"aaaa-1111":{"lockScreen":{}}}' | xxd -p | tr -d '\n')"
open "$APP"; sleep 8
[ -z "${PRINT_SCREENSHOTS:-}" ] || sample "$(pgrep -f "$APP/$PROGRAM" | head -1)" 5 -file "$WORK/sample.txt" >/dev/null 2>&1
sed -n '/com.apple.main-thread/,/^    [0-9]* Thread/p' "$WORK/sample.txt" 2>/dev/null | cut -c1-170 | head -60
sleep 4
grep -q 'action: lock the screen' ~/Library/Logs/Empreinte/events.log; check $? "a finger locks the screen"
grep -q 'lock screen: listening' ~/Library/Logs/Empreinte/events.log; check $? "and the lock screen then waits for a finger"
shot lock-screen 1
pkill -f "$APP/$PROGRAM"
tail -25 ~/Library/Logs/Empreinte/events.log
if [ "${PRINT_SCREENSHOTS:-}" = true ]; then
    for image in "$SHOTS"/screen-*.png "$SHOTS"/lock-screen.png; do
        sips -c 860 1200 "$image" --out "$WORK/one.png" >/dev/null
        sips -s format jpeg -s formatOptions 70 "$WORK/one.png" --out "$WORK/one.jpg" >/dev/null
        base64 -i "$WORK/one.jpg" | tr -d '\n' | fold -w 4000 | sed "s/^/IMAGE $(basename "$image" .png) /"; echo
    done
fi
exit $FAILED
