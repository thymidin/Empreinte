/*
 * sigfm_lite - OpenCV-free fingerprint matcher for small sensors.
 *
 * Copyright (C) 2022 Matthieu Charette, Natasha England-Elbro, Timur Mangliev
 * C port: Copyright (C) 2026 Hackintosh-Windows-Hello-Support contributors
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

/* One feature: integer position (0..255) and 128-byte SIFT descriptor. */
#define SIGFM_LITE_FEATURE_LEN 130
/* Upper bound accepted for one captured image. */
#define SIGFM_LITE_MAX_FEATURES 512

/* Extracts features from an 8-bit image (max 255x255), strongest first. Returns the count
 * and a malloc()ed buffer of count * SIGFM_LITE_FEATURE_LEN bytes, or -1. */
int sigfm_lite_extract (const uint8_t *pix,
                        int            width,
                        int            height,
                        uint8_t      **features);

/* Same, for sensors so small that plain extraction finds too few stable
 * features: evens out the local contrast and doubles the image first. Width and
 * height are limited to 127. Keeps the max strongest features. Not comparable
 * with sigfm_lite_extract(). */
int sigfm_lite_extract_small (const uint8_t *pix, int width, int height, int max, uint8_t **features);

/* How many places of an enrolled image and of a fresh scan coincide once the scan is
 * turned and shifted onto it, whatever the angle; *turn is then that angle in degrees.
 * Not scale invariant: both must come from the same kind of sensor. Stops counting
 * when there are more than enough. -1 means malformed input. */
int sigfm_lite_overlap (const uint8_t *enrolled,
                        size_t         enrolled_len,
                        const uint8_t *scan,
                        size_t         scan_len,
                        int           *turn);
