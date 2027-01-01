# Drivers that libfprint does not have

Drivers for fingerprint readers that upstream `libfprint` does not support, or not well enough. They are compiled into `fp_tool` and use the driver API exported by the bundled `libfprint-2.2.dylib`, changed only by `../protect_library.py`.

| USB ID | Mode | Driver | Status on macOS |
|---|---|---|---|
| `347d:0304` | Match-on-Host, 96×112 image | `betterlife347d_moh.c` | Works on a Ninkear A15 Pro (firmware 7.0.14.0) |
| `347d:0302` | Match-on-Chip | `betterlife347d_moc.c` (unmodified from arqueon) | Compiles and links; not tested |
| `04f3:0c4d`, `0c4f`, `0c63`, `0c6e` | Match-on-Host, 150×52 image | `elanpress.c`, from [filip-rs/libfprint](https://github.com/filip-rs/libfprint) | `0c4d` works (reported in [#1](https://github.com/thymidin/Empreinte/issues/1)); the others are not tested |

## Files

- `glance_fp_ext.c`: adds these drivers to the devices found by `FpContext`
- `betterlife347d-proto.c`, `sm3.c`, `sm4.c`: framing and SM2/SM3/SM4 secure channel
- `sigfm_lite.c`, `sift_lite.c`: SIGFM matcher and SIFT features in plain C, without OpenCV
- `elanpress-match.c`, `elanpress-sift.c`: matcher of `elanpress.c`
- `internal/`: private headers of libfprint 1.94.100. Refresh them whenever the dylib is updated
- `compat/openssl/`: prototypes of the libcrypto functions exported by the dylib

## Touches

The `0304` answers `B4/0` with an empty frame at once, and with a 9-byte frame when a finger lands on the sensor. A finger that rests there is never signalled again, and the reader stays silent until it is lifted. So every signal is a new touch: there is no need to wait for the finger to go away between two attempts. A signal within 300 ms of the last image is the same finger settling, and is ignored once.

## Matching

Features are extracted from the image after evening out its contrast and doubling its size. Measured on one real sensor, 24 varied touches of two fingers:

| Enrolled samples | Recognised, original image | Recognised, enlarged image |
|---|---|---|
| 8 | 59 % | 69 % |
| 15 | 80 % | 88 % |

Hence 20 samples per finger. No touch matched the other finger (0 of 128 pairs, all scores 0). On crops of the public NIST and libfprint sample prints, 0 of 12240 impostor attempts reached a score above 8; the threshold is 60.

## Safety

Only commands `A0`, `A2` and `B4` are sent to `0304`. Never add `D0`, `D1`, `D2` or `C3`: they restore or update the firmware, switch to the bootloader or control JTAG, and can brick the reader.

## Troubleshooting

```bash
G_MESSAGES_DEBUG=libfprint-betterlife347d ./fp_tool enroll --user "$USER" --store /tmp/fp-test/test.json --name Test
```

The log contains frame types, feature counts and scores, never images.
