#!/usr/bin/env python3
"""Changes made to fp_vendor/lib/libfprint-2.2.dylib: never empty a reader, and work with built-in ones.

Match-on-chip readers keep their fingers in the reader itself, next to those of Windows Hello. libfprint can erase them
all in two ways, both cut here in fp_vendor/lib/libfprint-2.2.dylib:
  - its Goodix driver empties the reader by itself, on opening, when it cannot read the list of fingers. It now reports
    the error instead (fp_init_cb_reset_or_complete in goodixmoc/goodix.c).
  - fp_device_clear_storage(), which Empreinte never calls, now stops the program.

fpi_device_configure_wakeup() only writes Linux power settings, and libfprint calls it for every reader that it finds. It
aborts when no hub is between the reader and the Mac, as with most built-in readers: it now returns at once.

Usage: protect_library.py [--check]      --check only tells whether all this is done; package.sh runs it for every release.
"""

import pathlib
import sys

LIBRARY = pathlib.Path(__file__).parent / "fp_vendor/lib/libfprint-2.2.dylib"
CHANGES = [
    # offset, original bytes, new bytes
    (0x2DBCF, "488b4a08" "4c8d3596244c00" "488d1507264c",
     "488b7f18" "4889d6" "5b" "415e" "5d" "e941fb0100" "90"),  # fpi_ssm_mark_failed (ssm, error)
    (0x5510, None, "0f0b"),  # ud2
    (0x49A10, "55", "c3"),  # ret
]


def main():
    data = bytearray(LIBRARY.read_bytes())
    check = "--check" in sys.argv
    for offset, original, new in CHANGES:
        new = bytes.fromhex(new)
        found = bytes(data[offset:offset + len(new)])
        if found == new:
            continue
        if check:
            sys.exit(f"error: {LIBRARY.name} is not changed as it has to be (at {offset:#x}): run protect_library.py")
        if original and found != bytes.fromhex(original):
            sys.exit(f"error: unknown version of {LIBRARY.name} (at {offset:#x}: {found.hex()})")
        data[offset:offset + len(new)] = new
    if not check:
        LIBRARY.write_bytes(data)


main()
