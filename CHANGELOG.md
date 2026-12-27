# Changelog

All notable changes to Empreinte. Each release's notes on GitHub are taken from this file.

## [0.6.0] - 2026-12-27

### Added
- A guided first launch, one thing at a time.
- Finger actions: while the Mac is unlocked, a finger can lock the screen, run a Shortcut or open an app. For the Betterlife reader only; off until you choose one.
- Adding or deleting a finger takes a finger you already added, or your password. An unlocked Mac used to be enough.
- The menu bar icon tells when Empreinte is paused or needs something, and its menu says what.
- An optional sound when a finger is recognized.

### Changed
- Adding a finger shows where to place it, and the print fills in as you go.
- A simpler window: your fingers and what they are for, the rest under Advanced.
- The print draws itself when it appears, with a new animation when a finger is recognized.
- The Mac unlocks a little sooner: Empreinte no longer waits until the reader is closed.
- Betterlife reader: half of the touches are now read 60 ms later, and the log says which. This is to find out which way reads better.

## [0.5.1] - 2026-12-27

### Fixed
- Readers that store fingers themselves, next to those of Windows Hello, can no longer be emptied. The Goodix driver could do it by itself when it failed to read the list of fingers; Empreinte now reports the error instead. No case of it was reported.

## [0.5.0] - 2026-12-25

First version announced as a beta.

### Added
- "Diagnostic" at the bottom of the window copies what a bug report needs: the reader, the USB devices and the log. No password, no fingerprint, no account name.

### Changed
- New installations are only notified of updates. Nothing changes where Empreinte was already used.

## [0.4.0] - 2026-12-25

### Added
- Your finger is learned as you use it: a touch that shows a little known part of it is added to what you enrolled, up to 12 of them.
- If the reader stops answering, the app says so and explains how to bring it back.
- The log shows how well each touch matched (numbers only), to help with readers that work badly.

### Changed
- Fingers are recognized at any angle, and more often. You can keep the fingers you enrolled, but enrolling them again helps: they were saved with less useful details.

## [0.3.0] - 2026-12-25

First public release.

### Added
- Unlock the lock screen with a finger.
- Answer macOS password windows: system settings, installers, passwords saved in browsers.
- `sudo` in Terminal, with a window that waits for the finger and a button to use the password instead.
- Animated fingerprint while the reader is waiting.
- Driver for the Blestech (Beseltech) / Betterlife `347d:0304` reader, and libfprint's drivers for other USB readers.
- Updates from GitHub: automatic, with a notification only, or by hand.
- The `sudo` module is updated together with the app, without asking. Changing the fingers that `sudo` accepts still takes an administrator.
- Access to the keychain is asked for when the app opens, never on the lock screen.
