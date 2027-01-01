# Third-party components

- [Hackintosh-Windows-Hello-Support](https://github.com/SukrutMannari/Hackintosh-Windows-Hello-Support) by Sukrut Mannari and [Glance](https://github.com/jonnyoo/glance) by Jonathan Zhou (MIT): `fp_tool`, lock detection, typing into the lock screen, basis of the sudo module
- [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) by Lakr233 (MIT): windows above the lock screen
- [Light-log/betterlife-347d-0304-fingerprint-linux](https://github.com/Light-log/betterlife-347d-0304-fingerprint-linux) (huellero): `347d:0304` protocol, SM2/SM3/SM4 channel (LGPL-2.1-or-later)
- [arqueon/betterlife-347d-libfprint](https://github.com/arqueon/betterlife-347d-libfprint) by Rubén García Sánchez: `347d:0302` driver (LGPL-2.1-or-later)
- [elanpress](https://github.com/filip-rs/libfprint) by Filip Spanne: driver and matcher for Elan touch readers, changed to store features instead of pictures (LGPL-2.1-or-later)
- SIGFM matcher by Matthieu Charette, Natasha England-Elbro and Timur Mangliev (LGPL-2.1-or-later)
- SIFT, ported from OpenCV in `sift_lite.c` (Apache-2.0)

`libfprint-2.2.dylib` is the prebuilt copy from Hackintosh-Windows-Hello-Support, changed by `reader/protect_library.py` on 2026-12-27, so that it cannot erase all the fingers stored in a reader, and on 2026-12-30, so that it no longer aborts on a reader without a USB hub. It is only loaded by `fp_tool`. Anyone may replace or relink it. The source of the drivers and `reader/build.sh` are in this repository.

Embedded upstream components inside `libfprint-2.2.dylib`:
- libfprint (https://gitlab.freedesktop.org/libfprint/libfprint) — GNU Lesser General Public License v2.1 or later (LGPL-2.1+)
- libgusb (https://github.com/hughsie/libgusb) — LGPL-2.1+
- GLib / GObject / GIO (https://gitlab.gnome.org/GNOME/glib) — LGPL-2.1+
- JSON-GLib (https://gitlab.gnome.org/GNOME/json-glib) — LGPL-2.1+
- libusb (https://libusb.info) — LGPL-2.1+
- Pixman (https://gitlab.freedesktop.org/pixman/pixman) — MIT
- OpenSSL 3 libcrypto (https://www.openssl.org) — Apache-2.0
- PCRE2 (https://github.com/PCRE2Project/pcre2) — BSD-3-Clause
- proxy-libintl (https://github.com/frida/proxy-libintl) — LGPL-2.0+ / BSD-style

The full texts of these licenses are in [licenses](licenses).
