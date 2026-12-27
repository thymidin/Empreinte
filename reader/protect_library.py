#!/usr/bin/env python3
"""Makes sure that Empreinte can never empty a fingerprint reader.

Match-on-chip readers keep their fingers in the reader itself, next to those of Windows Hello. libfprint can erase them
all in two ways, both cut here in fp_vendor/lib/libfprint-2.2.dylib:
  - its Goodix driver empties the reader by itself, on opening, when it cannot read the list of fingers. It now reports
    the error instead (fp_init_cb_reset_or_complete in goodixmoc/goodix.c).
  - fp_device_clear_storage(), which Empreinte never calls, now stops the program.

Usage: protect_library.py [--check]      --check only tells whether both are cut; package.sh runs it for every release.
"""

import pathlib
import sys

LIBRARY = pathlib.Path(__file__).parent / "fp_vendor/lib/libfprint-2.2.dylib"
CHANGES = [
    # offset, original bytes, new bytes
    (0x2DBCF, "488b4a08" "4c8d3596244c00" "488d1507264c",
     "488b7f18" "4889d6" "5b" "415e" "5d" "e941fb0100" "90"),  # fpi_ssm_mark_failed (ssm, error)
    (0x5510, None, "0f0b"),  # ud2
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
            sys.exit(f"error: {LIBRARY.name} could erase a reader (at {offset:#x}): run protect_library.py")
        if original and found != bytes.fromhex(original):
            sys.exit(f"error: unknown version of {LIBRARY.name} (at {offset:#x}: {found.hex()})")
        data[offset:offset + len(new)] = new
    if not check:
        LIBRARY.write_bytes(data)


main()
