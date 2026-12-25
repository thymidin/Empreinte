/*
 * sigfm_lite - OpenCV-free fingerprint matcher for small sensors.
 *
 * Started as a port of sigfm.cpp (libfprint merge request !418) on top of sift_lite
 * instead of OpenCV. Features are now compared by superposing both images, because
 * the original loses most turned fingers.
 *
 * Copyright (C) 2022 Matthieu Charette <matthieu.charette@gmail.com>
 * Copyright (c) 2022 Natasha England-Elbro <natasha@natashaee.me>
 * Copyright (c) 2022 Timur Mangliev <tigrmango@gmail.com>
 * C port: Copyright (C) 2026 Hackintosh-Windows-Hello-Support contributors
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#include "sigfm_lite.h"
#include "sift_lite.h"

#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/* Best descriptor distance against the next best. */
#define DISTANCE_MATCH 0.95f
/* Positions are in pixels of the doubled image, 0 to 255. */
#define SAME_PLACE     4
#define PLACE_MATCH    6.f
#define BASE_LENGTH    16.f
#define CELL           8
#define GRID           (256 / CELL)
/* No doubt is left long before this many. */
#define OVERLAP_ENOUGH 24

static int
clamp255 (long v)
{
  return v < 0 ? 0 : v > 255 ? 255 : (int) v;
}

static int
by_strength (const void *a, const void *b)
{
  const SiftLiteKeypoint *x = a, *y = b;
  float rx = fabsf (x->response), ry = fabsf (y->response);

  return (rx < ry) - (rx > ry);
}

/* The strongest features first, and max of them at most: another image of the same
 * finger will most likely have those too. */
static int
extract (const uint8_t *pix, int width, int height, int max, uint8_t **features)
{
  SiftLiteKeypoint *kps = NULL;
  uint8_t *buf;
  int n;

  if (!features || width > 255 || height > 255)
    return -1;
  *features = NULL;
  n = sift_lite_extract (pix, width, height, &kps);
  if (n < 0)
    return -1;
  if (n > 1)
    qsort (kps, (size_t) n, sizeof *kps, by_strength);
  if (n > max)
    n = max;

  buf = malloc ((size_t) (n ? n : 1) * SIGFM_LITE_FEATURE_LEN);
  if (!buf)
    {
      free (kps);
      return -1;
    }
  for (int i = 0; i < n; i++)
    {
      uint8_t *f = buf + (size_t) i * SIGFM_LITE_FEATURE_LEN;
      f[0] = (uint8_t) clamp255 (lrintf (kps[i].x));
      f[1] = (uint8_t) clamp255 (lrintf (kps[i].y));
      memcpy (f + 2, kps[i].desc, SIFT_LITE_DESC_LEN);
    }
  free (kps);
  *features = buf;
  return n;
}

int
sigfm_lite_extract (const uint8_t *pix, int width, int height, uint8_t **features)
{
  return extract (pix, width, height, SIGFM_LITE_MAX_FEATURES, features);
}

#define CONTRAST_RADIUS 7
#define CONTRAST_GAIN   45.f
#define CONTRAST_LIMIT  2.5f

int
sigfm_lite_extract_small (const uint8_t *pix, int width, int height, int max, uint8_t **features)
{
  float *even;
  uint8_t *big;
  int n;

  if (!features || width < 2 || height < 2 || width > 127 || height > 127 ||
      max < 1 || max > SIGFM_LITE_MAX_FEATURES)
    return -1;
  *features = NULL;
  even = malloc (sizeof *even * (size_t) width * height);
  big = malloc ((size_t) 4 * width * height);
  if (!even || !big)
    {
      free (even);
      free (big);
      return -1;
    }

  for (int y = 0; y < height; y++)
    for (int x = 0; x < width; x++)
      {
        float sum = 0, sum2 = 0, d;
        int cnt = 0;

        for (int j = -CONTRAST_RADIUS; j <= CONTRAST_RADIUS; j++)
          for (int i = -CONTRAST_RADIUS; i <= CONTRAST_RADIUS; i++)
            if (x + i >= 0 && x + i < width && y + j >= 0 && y + j < height)
              {
                float v = pix[(y + j) * width + x + i];
                sum += v;
                sum2 += v * v;
                cnt++;
              }
        sum /= cnt;
        d = (pix[y * width + x] - sum) / sqrtf (fmaxf (sum2 / cnt - sum * sum, 0) + 9);
        d = d > CONTRAST_LIMIT ? CONTRAST_LIMIT : d < -CONTRAST_LIMIT ? -CONTRAST_LIMIT : d;
        even[y * width + x] = 128 + CONTRAST_GAIN * d;
      }

  for (int y = 0; y < 2 * height; y++)
    for (int x = 0; x < 2 * width; x++)
      {
        int x0 = x / 2, y0 = y / 2;
        int x1 = x0 + 1 < width ? x0 + 1 : x0, y1 = y0 + 1 < height ? y0 + 1 : y0;
        float fx = (x & 1) * 0.5f, fy = (y & 1) * 0.5f;
        float top = (1 - fx) * even[y0 * width + x0] + fx * even[y0 * width + x1];
        float bottom = (1 - fx) * even[y1 * width + x0] + fx * even[y1 * width + x1];

        big[y * 2 * width + x] = (uint8_t) ((1 - fy) * top + fy * bottom);
      }

  n = extract (big, 2 * width, 2 * height, max, features);
  memset (even, 0, sizeof *even * (size_t) width * height);
  memset (big, 0, (size_t) 4 * width * height);
  free (even);
  free (big);
  return n;
}

static int
desc_dist2 (const uint8_t *a, const uint8_t *b)
{
  int s = 0;

  for (int i = 0; i < SIFT_LITE_DESC_LEN; i++)
    {
      int d = (int) a[i] - b[i];
      s += d * d;
    }
  return s;
}

/* The same place on the finger, seen in both images. */
typedef struct
{
  float x1, y1, x2, y2;
} Pair;

/* Features that are the best match of each other. A match also has to be a little
 * better than the next one found elsewhere in the image. */
static int
find_pairs (const uint8_t *enrolled, int ne, const uint8_t *scan, int ns, Pair *pairs)
{
  int best_of_scan[SIGFM_LITE_MAX_FEATURES], distance_of_scan[SIGFM_LITE_MAX_FEATURES];
  int match[SIGFM_LITE_MAX_FEATURES], n = 0;

  for (int j = 0; j < ns; j++)
    {
      best_of_scan[j] = -1;
      distance_of_scan[j] = INT_MAX;
    }
  for (int i = 0; i < ne; i++)
    {
      const uint8_t *e = enrolled + i * SIGFM_LITE_FEATURE_LEN;
      int d1 = INT_MAX, d2 = INT_MAX, best = -1;

      for (int j = 0; j < ns; j++)
        {
          const uint8_t *f = scan + j * SIGFM_LITE_FEATURE_LEN;
          const uint8_t *b = scan + (best < 0 ? j : best) * SIGFM_LITE_FEATURE_LEN;
          int elsewhere = abs (b[0] - f[0]) > SAME_PLACE || abs (b[1] - f[1]) > SAME_PLACE;
          int d = desc_dist2 (e + 2, f + 2);

          if (d < distance_of_scan[j])
            {
              distance_of_scan[j] = d;
              best_of_scan[j] = i;
            }
          if (d < d1)
            {
              if (elsewhere)
                d2 = d1;
              d1 = d;
              best = j;
            }
          else if (d < d2 && elsewhere)
            {
              d2 = d;
            }
        }
      match[i] = sqrtf ((float) d1) < DISTANCE_MATCH * sqrtf ((float) d2) ? best : -1;
    }

  for (int i = 0; i < ne; i++)
    if (match[i] >= 0 && best_of_scan[match[i]] == i)
      {
        const uint8_t *e = enrolled + i * SIGFM_LITE_FEATURE_LEN;
        const uint8_t *f = scan + match[i] * SIGFM_LITE_FEATURE_LEN;

        pairs[n++] = (Pair) { e[0], e[1], f[0], f[1] };
      }
  return n;
}

int
sigfm_lite_overlap (const uint8_t *enrolled, size_t enrolled_len,
                    const uint8_t *scan, size_t scan_len, int *turn)
{
  size_t ne = enrolled_len / SIGFM_LITE_FEATURE_LEN, ns = scan_len / SIGFM_LITE_FEATURE_LEN;
  Pair p[SIGFM_LITE_MAX_FEATURES];
  int n, best = 0;

  if (!enrolled || !scan ||
      enrolled_len % SIGFM_LITE_FEATURE_LEN || scan_len % SIGFM_LITE_FEATURE_LEN ||
      ne > SIGFM_LITE_MAX_FEATURES || ns > SIGFM_LITE_MAX_FEATURES)
    return -1;

  n = find_pairs (enrolled, (int) ne, scan, (int) ns, p);

  /* Two pairs at the same distance give one way to turn and shift the scan onto the
   * enrolled image. Count the pairs that fall into place with it. */
  for (int a = 0; a < n && best < OVERLAP_ENOUGH; a++)
    for (int b = a + 1; b < n && best < OVERLAP_ENOUGH; b++)
      {
        uint32_t used1[GRID] = { 0 }, used2[GRID] = { 0 };
        float ax = p[b].x1 - p[a].x1, ay = p[b].y1 - p[a].y1;
        float bx = p[b].x2 - p[a].x2, by = p[b].y2 - p[a].y2;
        float l1 = sqrtf (ax * ax + ay * ay), l2 = sqrtf (bx * bx + by * by);
        float c, s, len, x1, y1, x2, y2;
        int count = 0;

        if (l1 < BASE_LENGTH || l2 < BASE_LENGTH || fabsf (l1 - l2) > PLACE_MATCH)
          continue;
        c = ax * bx + ay * by;
        s = ax * by - ay * bx;
        len = sqrtf (c * c + s * s);
        c /= len;
        s /= len;
        x1 = (p[a].x1 + p[b].x1) / 2;
        y1 = (p[a].y1 + p[b].y1) / 2;
        x2 = (p[a].x2 + p[b].x2) / 2;
        y2 = (p[a].y2 + p[b].y2) / 2;

        for (int i = 0; i < n; i++)
          {
            float x = p[i].x1 - x1, y = p[i].y1 - y1;
            float dx = c * x - s * y + x2 - p[i].x2, dy = s * x + c * y + y2 - p[i].y2;

            if (dx * dx + dy * dy <= PLACE_MATCH * PLACE_MATCH)
              {
                /* Several features often sit on one spot: count the spot once. */
                uint32_t bit1 = 1u << ((int) p[i].x1 / CELL), bit2 = 1u << ((int) p[i].x2 / CELL);
                uint32_t *row1 = &used1[(int) p[i].y1 / CELL], *row2 = &used2[(int) p[i].y2 / CELL];

                if (!(*row1 & bit1) && !(*row2 & bit2))
                  {
                    *row1 |= bit1;
                    *row2 |= bit2;
                    count++;
                  }
              }
          }
        if (count > best)
          {
            best = count;
            if (turn)
              *turn = (int) lrintf (atan2f (s, c) * (float) (180 / M_PI));
          }
      }
  return best;
}
