# Changelog

All notable changes to Empreinte. Each release's notes on GitHub are taken from this file.

## [0.3.0] - 2026-12-25

First public release.

### Added
- Unlock the lock screen with a finger.
- Answer macOS password windows: system settings, installers, passwords saved in browsers.
- `sudo` in Terminal, with a window that waits for the finger and a button to use the password instead.
- Animated fingerprint while the reader is waiting.
- Fingers are recognized at any angle, and learned as you use them: a touch that shows a little known part of the finger is added to it.
- If the reader stops answering, the app says so and explains how to bring it back.
- Driver for the Blestech (Beseltech) / Betterlife `347d:0304` reader, and libfprint's drivers for other USB readers.
- Updates from GitHub: automatic, with a notification only, or by hand.
- The `sudo` module is updated together with the app, without asking. Changing the fingers that `sudo` accepts still takes an administrator.
- Access to the keychain is asked for when the app opens, never on the lock screen.
