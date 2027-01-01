<p align="center"><img src="resources/icon.png" width="128" alt="Empreinte icon"></p>

<h1 align="center">Empreinte</h1>

Unlock a Hackintosh with a USB fingerprint reader, Touch ID style. *Empreinte* is French for *print*.

> [!WARNING]
> **Beta.** So far it has been used on one computer, with one reader (`347d:0304`). It types your Mac password for you: read [Security](#security) first, and keep your password at hand.

<p align="center">
  <img src="docs/window.png" width="380" alt="Main window: the reader is ready, one finger, and what it is used for">
  <img src="docs/enroll.png" width="320" alt="Adding a finger: a drawing shows where to place it">
</p>
<p align="center">
  <img src="docs/sudo.png" width="308" alt="Window asking for a finger to allow a sudo command">
</p>

- **Lock screen**: touch the reader instead of typing your password
- **macOS password windows**: system settings, installers, passwords saved in browsers
- **`sudo` in Terminal**, with its own window while it waits for your finger
- Recognizes your finger at any angle, and learns it as you use it
- When a finger is not recognized well any more (dry skin, a cut), ten touches improve it (Betterlife reader only)
- Can lock the screen, run a Shortcut or open an app with a finger while the Mac is unlocked (Betterlife reader only)
- An animated fingerprint shows when to touch, when a finger is refused and when it is recognized
- Lives in the menu bar, in English and French
- Updates itself from GitHub releases

Needs macOS 15 or later on an Intel or AMD PC.

## Readers

| Reader | Status |
|---|---|
| Blestech (Beseltech) / Betterlife `347d:0304` | Tested |
| Blestech / Betterlife `347d:0302` | Driver included, not tested |
| Elan touch reader `04f3:0c4d` | Tested by [@wh41ev3r](https://github.com/wh41ev3r) ([#1](https://github.com/thymidin/Empreinte/issues/1)) |
| Elan touch readers `04f3:0c4f`, `0c63`, `0c6e` | Same driver, not tested |
| USB readers supported by [libfprint](https://fprint.freedesktop.org/supported-devices.html) (Goodix, Synaptics, Elan, Egis, FocalTech, FPC, Realtek, Validity, AuthenTec, DigitalPersona…) | Drivers for about thirty families included, not tested |

If yours works, or does not, please [open an issue](../../issues/new/choose) with the text that **Copy** gives you at the bottom of the window.

## Install

1. Download `Empreinte.zip` from the [latest release](../../releases/latest), unzip it and move **Empreinte** to Applications.
2. The app is not notarized by Apple, so macOS blocks it. Allow it in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Empreinte.app
   ```
3. Open Empreinte and follow the steps: Accessibility permission, Mac password, finger. `sudo` is optional.

When macOS asks for access to the keychain, choose **Always Allow**.

Empreinte and Glance cannot share the reader: keep only one of them open.

### Updates

Empreinte looks for a new release once a day. At the bottom of its window, choose whether to only **notify you** (default), **install it automatically**, or do nothing. An automatic update waits until the screen is unlocked and Empreinte is not in use, then restarts the app. Your password, fingers and permissions are kept.

If `sudo` is turned on, its module is updated too, with your saved password. Adding or deleting a finger never changes what `sudo` accepts until you click **Update…** and agree as an administrator.

### Build it yourself

With Xcode 26 or its command line tools (`xcode-select --install`):

```bash
bash installer.sh
```

It builds the app on your Mac and puts it in Applications. If you have a free "Apple Development" certificate, it is used to sign the app.

## Security

A USB reader does not have the hardware protection of Touch ID. Empreinte is a convenience, not an extra layer of security.

- Your Mac password is stored in the keychain. The app reads it once when it opens and keeps it in memory while it runs. It types it only on the lock screen, or in a window that belongs to macOS itself.
- Adding or deleting a finger takes a finger that you already added, or your password.
- Your fingers stay on the Mac, as feature points rather than pictures. The app connects to the Internet only to look for updates on GitHub.
- Updates are downloaded over HTTPS and compared with the SHA-256 checksum published next to them. They are not signed by Apple. Whoever controls this repository controls what is installed, which is why automatic updates are off by default.
- The password is required after a restart, after 5 refused fingers, and when it has not been typed for 48 hours.
- `sudo` only uses its own copies of the reader tool and of your fingers, which belong to root. The window it opens can show what happens, but cannot approve anything.
- Some readers store the fingers themselves, next to those of Windows Hello. Empreinte only ever deletes the ones it enrolled: the commands that empty a reader are cut out of its drivers (`reader/protect_library.py`).
- Without a paid Apple certificate, macOS recognizes the app by its identifier only. A malicious program already running on your Mac could use the same identifier to inherit its Accessibility permission.

## Uninstall

1. In Empreinte, click **Turn off…** on the `sudo` line if you had turned it on. Quit the app and move it to the Trash.
2. Delete the saved password and fingers in Terminal:
   ```bash
   security delete-generic-password -s io.github.thymidin.empreinte
   rm -r ~/Library/"Application Support"/Empreinte
   ```

If the app was deleted before turning `sudo` off:

```bash
sudo sed -i '' '/pam_empreinte/d' /etc/pam.d/sudo_local
sudo rm -r /usr/local/libexec/empreinte "/Library/Application Support/Empreinte"
```

## Credits

Empreinte reuses parts of [Hackintosh-Windows-Hello-Support](https://github.com/SukrutMannari/Hackintosh-Windows-Hello-Support) by Sukrut Mannari and [Glance](https://github.com/jonnyoo/glance) by Jonathan Zhou. See [LICENSE](LICENSE) and [THIRD-PARTY.md](THIRD-PARTY.md). Developed with the help of Claude.

Thanks to [@wh41ev3r](https://github.com/wh41ev3r) for reporting that Elan readers did not work, and for testing each fix.

Touch ID is a trademark of Apple Inc. This project is not affiliated with Apple.
