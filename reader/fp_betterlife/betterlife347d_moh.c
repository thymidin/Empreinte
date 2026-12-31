/*
 * Blestech / Betterlife 347d:0304 match-on-host driver for libfprint.
 *
 * The sensor only delivers a 96x112 image, which holds too few minutiae for the
 * NBIS matcher built into libfprint's FpImageDevice. This is therefore a plain
 * FpDevice that stores SIGFM (SIFT) features in the FpPrint and matches them
 * itself, so it runs on an unmodified upstream libfprint, without OpenCV.
 *
 * Protocol knowledge (secure channel, finger detection, single-request image
 * read) comes from the original betterlife347d.c libfprint driver:
 *   Copyright (C) 2026 huellero project
 *   https://github.com/Light-log/betterlife-347d-0304-fingerprint-linux
 *   https://github.com/arqueon/betterlife-347d-libfprint
 * Copyright (C) 2026 Hackintosh-Windows-Hello-Support contributors
 *
 * SAFETY: only 0xA0, 0xA2 and 0xB4 are ever sent. Firmware restore/update, mode
 * switch and JTAG commands (0xD0, 0xD1, 0xD2, 0xC3) must never be added here.
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#define FP_COMPONENT "betterlife347d"

#include "glance_fp_ext.h"
#include "drivers_api.h"
#include "betterlife347d-proto.h"
#include "sigfm_lite.h"

#include <openssl/crypto.h>
#include <stdlib.h>
#include <string.h>

#define BTL_EP_OUT          (0x02 | FPI_USB_ENDPOINT_OUT)
#define BTL_EP_IN           (0x01 | FPI_USB_ENDPOINT_IN)

#define BTL_IO_TIMEOUT      4000
#define BTL_HS_TIMEOUT      3000
#define BTL_DRAIN_TIMEOUT   120
#define BTL_DRAIN_READS     24
#define BTL_HS_RETRIES      3
#define BTL_OPEN_TIMEOUT    1500
/* Failed handshakes before the reader is reset. */
#define BTL_HS_BEFORE_RESET 2
#define BTL_RESET_SETTLE_MS 500
/* B4/0 is re-sent as a keepalive when no finger shows up for this long. */
#define BTL_WAIT_FINGER_MS  4000
/* The reader stays completely silent while a finger rests on it. */
#define BTL_MAX_SILENT      5
/* A touch this soon after the previous image is the same finger settling. */
#define BTL_BOUNCE_US       (300 * 1000)

#define BTL_RX_CAP          32768
#define BTL_RX_CHUNK        16384     /* multiple of wMaxPacketSize (64) */
#define BTL_MAX_FRAME       (BTL_IMG_SIZE + 64)

/* Measured on a 96x112 sensor with varied touches: a finger is recognised about
 * 7 times out of 10 with 8 samples, 9 out of 10 with 15. */
#define BTL_STAGES          20
#define BTL_MIN_FEATURES    25
#define BTL_MIN_ENROLL      50
/* Keeps a finger of BTL_STAGES + BTL_LEARNED samples below fp_tool's 2 MiB limit. */
#define BTL_MAX_FEATURES    280
/* Places that must coincide with one enrolled sample. On crops of public sample
 * prints, other fingers reach 6 and 9 touches out of 10 of the right one 10 or more. */
#define BTL_MIN_OVERLAP     10
/* A touch that fewer samples than this recognise shows a part of the finger that
 * is not well known yet: it is added to the finger, as Touch ID does. */
#define BTL_WELL_KNOWN      3
/* Time given to a finger to settle before its image is read. Measured over a day of real
 * touches, half of them with it: about 200 features instead of 140. */
#define BTL_SETTLE_MS       60
/* Samples added that way. The oldest one makes room, never an enrolled one. */
#define BTL_LEARNED         18
/* 2: features of the evened-out, enlarged image. */
#define BTL_PRINT_VERSION   2

enum {
  FRAME_IGNORE,
  FRAME_DONE,
};

enum open_states {
  OPEN_DRAIN,
  OPEN_A0_SEND,
  OPEN_A0_READ,
  OPEN_A2_SEND,
  OPEN_A2_READ,
  OPEN_NUM_STATES,
};

enum capture_states {
  CAP_WAIT_SEND,
  CAP_WAIT_META,
  CAP_IMG_SEND,
  CAP_IMG_READ,
  CAP_NUM_STATES,
};

struct _FpiDeviceBetterlife347d
{
  FpDevice      parent;

  BtlHandshake *hs;
  guint8        pub[65];
  guint8        sess[BTL_SESSKEY_LEN];
  gint          hs_retries;
  gboolean      was_reset;
  gint          drain_left;

  guint8        tx[256];
  guint8        rx[BTL_RX_CAP];
  guint8        frame[BTL_MAX_FRAME + 8];
  gsize         rx_got;
  gboolean      rx_encrypted;
  gint          rx_frames;      /* frames seen since the last command */
  gint          silent;         /* consecutive waits without any frame */

  gint64        image_us;       /* when the last image arrived */
  guint         stages;         /* touches asked for by this enrollment */
  gboolean      bounce;         /* this touch followed it at once */
  gboolean      bounce_ignored;
  guint8        img[BTL_IMG_SIZE];
  GPtrArray    *samples;        /* GBytes, one per enroll stage */
};

G_DECLARE_FINAL_TYPE (FpiDeviceBetterlife347d, fpi_device_betterlife347d, FPI,
                      DEVICE_BETTERLIFE347D, FpDevice);
G_DEFINE_TYPE (FpiDeviceBetterlife347d, fpi_device_betterlife347d, FP_TYPE_DEVICE);

/* ---- framed USB I/O --------------------------------------------------------- */

static int btl_on_frame (FpiDeviceBetterlife347d *self,
                         FpiSsm                  *ssm,
                         guint8                   cmd,
                         const guint8            *data,
                         gsize                    dlen);
static void btl_on_timeout (FpiDeviceBetterlife347d *self,
                            FpiSsm                  *ssm);

static void btl_open_recover (FpiDeviceBetterlife347d *self,
                              FpiSsm                  *ssm);

static gboolean
btl_is_timeout (const GError *error)
{
  return g_error_matches (error, G_USB_DEVICE_ERROR, G_USB_DEVICE_ERROR_TIMED_OUT);
}

static void
btl_send_cb (FpiUsbTransfer *transfer, FpDevice *dev, gpointer user_data, GError *error)
{
  if (error && btl_is_timeout (error) &&
      fpi_device_get_current_action (dev) == FPI_DEVICE_ACTION_OPEN)
    {
      /* A healthy reader always accepts a command: this one is stuck. */
      g_error_free (error);
      btl_open_recover (FPI_DEVICE_BETTERLIFE347D (dev), transfer->ssm);
      return;
    }
  fpi_ssm_usb_transfer_cb (transfer, dev, user_data, error);
}

static void
btl_send (FpiDeviceBetterlife347d *self, FpiSsm *ssm, guint8 cmd, guint8 sub,
          const guint8 *data, gsize dlen, gboolean encrypted)
{
  FpiUsbTransfer *t;
  gssize n = btl_frame_build (self->tx, sizeof self->tx, cmd, sub, data, dlen,
                              encrypted ? self->sess : NULL, NULL);

  if (n < 0)
    {
      fpi_ssm_mark_failed (ssm, fpi_device_error_new (FP_DEVICE_ERROR_PROTO));
      return;
    }

  self->rx_got = 0;
  self->rx_frames = 0;
  self->rx_encrypted = encrypted;

  t = fpi_usb_transfer_new (FP_DEVICE (self));
  t->ssm = ssm;
  t->short_is_error = TRUE;
  fpi_usb_transfer_fill_bulk_full (t, BTL_EP_OUT, self->tx, n, NULL);
  fpi_usb_transfer_submit (t,
                           fpi_device_get_current_action (FP_DEVICE (self)) == FPI_DEVICE_ACTION_OPEN ?
                           BTL_OPEN_TIMEOUT : BTL_IO_TIMEOUT,
                           fpi_device_get_cancellable (FP_DEVICE (self)),
                           btl_send_cb, NULL);
}

/* Hands every complete frame in rx to btl_on_frame() until one is accepted.
 * Several frames may arrive in one transfer (B4/0 ack and metadata usually do),
 * and leftovers of an interrupted request may precede the one we wait for. */
static int
btl_process_rx (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  int res = FRAME_IGNORE;

  while (res == FRAME_IGNORE && self->rx_got >= 5)
    {
      const guint8 *data;
      guint8 cmd = 0, sub = 0;
      guint32 dlen = 0, len;
      gsize flen;

      len = self->rx[1] | self->rx[2] << 8 | self->rx[3] << 16 | (guint32) self->rx[4] << 24;
      if (self->rx[0] != 0xAA || len < 20 || len > BTL_MAX_FRAME)
        {
          const guint8 *next = memchr (self->rx + 1, 0xAA, self->rx_got - 1);
          gsize skip = next ? (gsize) (next - self->rx) : self->rx_got;

          self->rx_got -= skip;
          memmove (self->rx, self->rx + skip, self->rx_got);
          continue;
        }

      flen = (gsize) len + 5;
      if (self->rx_got < flen)
        break;

      /* Take the frame out first: btl_on_frame() may send the next command,
       * which resets rx. */
      memcpy (self->frame, self->rx, flen);
      self->rx_got -= flen;
      memmove (self->rx, self->rx + flen, self->rx_got);

      self->rx_frames++;
      data = btl_frame_parse (self->frame, flen, self->rx_encrypted ? self->sess : NULL,
                              &cmd, &sub, &dlen);
      if (data)
        {
          fp_dbg ("frame cmd=0x%02x/%u dlen=%u", cmd, sub, dlen);
        }
      else
        {
          fp_dbg ("undecodable frame, %zu bytes", flen);
          cmd = 0;
          dlen = 0;
        }
      res = btl_on_frame (self, ssm, cmd, data, dlen);
      OPENSSL_cleanse (self->frame, flen);
    }

  return res;
}

static void btl_read (FpiDeviceBetterlife347d *self,
                      FpiSsm                  *ssm,
                      guint                    timeout_ms);

static void
btl_read_cb (FpiUsbTransfer *transfer, FpDevice *dev, gpointer user_data, GError *error)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);
  gsize got = transfer->actual_length > 0 ? (gsize) transfer->actual_length : 0;

  if (error && !btl_is_timeout (error))
    {
      fpi_ssm_mark_failed (transfer->ssm, error);
      return;
    }

  if (got > 0)
    {
      if (self->rx_got + got > sizeof self->rx)
        self->rx_got = 0;
      memcpy (self->rx + self->rx_got, transfer->buffer, got);
      OPENSSL_cleanse (transfer->buffer, got);
      self->rx_got += got;
      if (btl_process_rx (self, transfer->ssm) == FRAME_DONE)
        {
          g_clear_error (&error);
          return;
        }
    }

  if (error)
    {
      g_error_free (error);
      btl_on_timeout (self, transfer->ssm);
      return;
    }

  btl_read (self, transfer->ssm, GPOINTER_TO_UINT (user_data));
}

static void
btl_read (FpiDeviceBetterlife347d *self, FpiSsm *ssm, guint timeout_ms)
{
  FpiUsbTransfer *t = fpi_usb_transfer_new (FP_DEVICE (self));

  t->ssm = ssm;
  fpi_usb_transfer_fill_bulk (t, BTL_EP_IN, BTL_RX_CHUNK);
  fpi_usb_transfer_submit (t, timeout_ms, fpi_device_get_cancellable (FP_DEVICE (self)),
                           btl_read_cb, GUINT_TO_POINTER (timeout_ms));
}

/* ---- open: drain + SM2/SM3/SM4 handshake ------------------------------------ */

static void btl_open_ssm (FpiSsm   *ssm,
                          FpDevice *dev);
static void btl_capture_ssm (FpiSsm   *ssm,
                             FpDevice *dev);

/* A0 init payload observed on the wire before the SM2 exchange. */
static const guint8 btl_a0_init[] = { 1, 0, 1, 1, 3, 0x11, 0 };

/* The reader keeps its power across a restart, and can be left stuck by the
 * previous system or by an interrupted capture. A USB reset, tried once per
 * open, brings it back without shutting the computer down. */
static void
btl_open_recover (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  GUsbDevice *usb = fpi_device_get_usb_device (FP_DEVICE (self));
  g_autoptr(GError) error = NULL;

  if (self->was_reset)
    {
      fpi_ssm_mark_failed (ssm, fpi_device_error_new_msg (FP_DEVICE_ERROR_PROTO,
                                                          "Betterlife sensor does not answer "
                                                          "(shut the computer down completely to reset it)"));
      return;
    }

  fp_dbg ("reader does not answer, resetting it");
  self->was_reset = TRUE;
  g_usb_device_release_interface (usb, 0, 0, NULL);
  if (!g_usb_device_reset (usb, &error))
    {
      fp_dbg ("reset failed: %s", error->message);
      g_clear_error (&error);
    }
  if (!g_usb_device_claim_interface (usb, 0, 0, &error))
    {
      fpi_ssm_mark_failed (ssm, g_steal_pointer (&error));
      return;
    }
  fpi_ssm_jump_to_state_delayed (ssm, OPEN_DRAIN, BTL_RESET_SETTLE_MS);
}

static void
btl_open_retry (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  if (!self->was_reset && self->hs_retries + 1 >= BTL_HS_BEFORE_RESET)
    {
      self->hs_retries++;
      btl_open_recover (self, ssm);
      return;
    }
  if (self->hs_retries++ < BTL_HS_RETRIES)
    {
      fp_dbg ("handshake failed, retry %d/%d", self->hs_retries, BTL_HS_RETRIES);
      fpi_ssm_jump_to_state (ssm, OPEN_DRAIN);
      return;
    }
  fpi_ssm_mark_failed (ssm, fpi_device_error_new_msg (FP_DEVICE_ERROR_PROTO,
                                                      "Betterlife secure channel handshake failed"));
}

static void
btl_drain_cb (FpiUsbTransfer *transfer, FpDevice *dev, gpointer user_data, GError *error)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);
  FpiUsbTransfer *t;

  if (error && !btl_is_timeout (error))
    {
      fpi_ssm_mark_failed (transfer->ssm, error);
      return;
    }
  if (error || --self->drain_left <= 0)
    {
      g_clear_error (&error);
      fpi_ssm_next_state (transfer->ssm);
      return;
    }

  t = fpi_usb_transfer_new (dev);
  t->ssm = transfer->ssm;
  fpi_usb_transfer_fill_bulk (t, BTL_EP_IN, BTL_RX_CHUNK);
  fpi_usb_transfer_submit (t, BTL_DRAIN_TIMEOUT, fpi_device_get_cancellable (dev),
                           btl_drain_cb, NULL);
}

static void
btl_open_ssm (FpiSsm *ssm, FpDevice *dev)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);

  switch (fpi_ssm_get_cur_state (ssm))
    {
    case OPEN_DRAIN:
      {
        FpiUsbTransfer *t = fpi_usb_transfer_new (dev);

        self->drain_left = BTL_DRAIN_READS;
        t->ssm = ssm;
        fpi_usb_transfer_fill_bulk (t, BTL_EP_IN, BTL_RX_CHUNK);
        fpi_usb_transfer_submit (t, BTL_DRAIN_TIMEOUT, fpi_device_get_cancellable (dev),
                                 btl_drain_cb, NULL);
        break;
      }

    case OPEN_A0_SEND:
      btl_send (self, ssm, 0xA0, 0, btl_a0_init, sizeof btl_a0_init, FALSE);
      break;

    case OPEN_A2_SEND:
      if (!btl_handshake_pubkey (self->hs, self->pub))
        {
          fpi_ssm_mark_failed (ssm, fpi_device_error_new (FP_DEVICE_ERROR_GENERAL));
          break;
        }
      btl_send (self, ssm, 0xA2, 0, self->pub, sizeof self->pub, FALSE);
      break;

    case OPEN_A0_READ:
    case OPEN_A2_READ:
      btl_read (self, ssm, BTL_HS_TIMEOUT);
      break;

    default:
      g_assert_not_reached ();
    }
}

static void
btl_open_done (FpiSsm *ssm, FpDevice *dev, GError *error)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);

  g_clear_pointer (&self->hs, btl_handshake_free);
  if (error)
    g_usb_device_release_interface (fpi_device_get_usb_device (dev), 0, 0, NULL);
  else
    fp_dbg ("secure channel established");
  fpi_device_open_complete (dev, error);
}

static void
btl_dev_open (FpDevice *dev)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);
  GError *error = NULL;

  if (!g_usb_device_claim_interface (fpi_device_get_usb_device (dev), 0, 0, &error))
    {
      fpi_device_open_complete (dev, error);
      return;
    }

  self->hs = btl_handshake_new ();
  if (!self->hs)
    {
      g_usb_device_release_interface (fpi_device_get_usb_device (dev), 0, 0, NULL);
      fpi_device_open_complete (dev, fpi_device_error_new (FP_DEVICE_ERROR_GENERAL));
      return;
    }

  self->hs_retries = 0;
  self->was_reset = FALSE;
  self->image_us = 0;
  self->bounce_ignored = FALSE;
  fpi_ssm_start (fpi_ssm_new (dev, btl_open_ssm, OPEN_NUM_STATES), btl_open_done);
}

static void
btl_dev_close (FpDevice *dev)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);
  GError *error = NULL;

  OPENSSL_cleanse (self->sess, sizeof self->sess);
  OPENSSL_cleanse (self->rx, sizeof self->rx);
  g_usb_device_release_interface (fpi_device_get_usb_device (dev), 0, 0, &error);
  fpi_device_close_complete (dev, error);
}

/* ---- templates ---------------------------------------------------------------- */

static GBytes *
btl_extract (FpiDeviceBetterlife347d *self, int minimum, int maximum)
{
  guint8 *features = NULL;
  int n = sigfm_lite_extract_small (self->img, BTL_IMG_W, BTL_IMG_H, maximum, &features);
  GBytes *sample = NULL;

  OPENSSL_cleanse (self->img, sizeof self->img);
  fp_dbg ("image has %d features (minimum %d)", n, minimum);
  if (n >= minimum)
    sample = g_bytes_new (features, (gsize) n * SIGFM_LITE_FEATURE_LEN);
  if (features && n > 0)
    OPENSSL_cleanse (features, (gsize) n * SIGFM_LITE_FEATURE_LEN);
  free (features);
  return sample;
}

static void
btl_set_samples (FpPrint *print, GPtrArray *samples)
{
  GVariantBuilder builder;

  g_variant_builder_init (&builder, G_VARIANT_TYPE ("aay"));
  for (guint i = 0; i < samples->len; i++)
    {
      gsize len;
      gconstpointer data = g_bytes_get_data (g_ptr_array_index (samples, i), &len);

      g_variant_builder_add_value (&builder,
                                   g_variant_new_fixed_array (G_VARIANT_TYPE_BYTE, data, len, 1));
    }

  g_object_set (print, "fpi-data",
                g_variant_new ("(uaay)", (guint32) BTL_PRINT_VERSION, &builder), NULL);
}

static GVariant *
btl_get_samples (FpPrint *print)
{
  g_autoptr(GVariant) var = NULL;
  GVariant *samples = NULL;
  guint32 version = 0;

  g_object_get (print, "fpi-data", &var, NULL);
  if (!var || !g_variant_is_of_type (var, G_VARIANT_TYPE ("(uaay)")))
    return NULL;
  g_variant_get (var, "(u@aay)", &version, &samples);
  if (version != BTL_PRINT_VERSION)
    g_clear_pointer (&samples, g_variant_unref);
  return samples;
}

/* How many samples of the finger recognise this touch, BTL_WELL_KNOWN at most. */
static int
btl_count_matches (FpPrint *print, GBytes *scan, int *overlap, int *turn, int *closest)
{
  g_autoptr(GVariant) samples = btl_get_samples (print);
  gsize scan_len;
  gconstpointer scan_data = g_bytes_get_data (scan, &scan_len);
  int matches = 0;

  for (gsize i = 0; samples && i < g_variant_n_children (samples) && matches < BTL_WELL_KNOWN; i++)
    {
      g_autoptr(GVariant) child = g_variant_get_child_value (samples, i);
      gsize len = 0;
      gconstpointer data = g_variant_get_fixed_array (child, &len, 1);
      int angle = 0;
      int places = data ? sigfm_lite_overlap (data, len, scan_data, scan_len, &angle) : -1;

      fp_dbg ("sample %zu: %d places at %d degrees", i, places, angle);
      if (places > *overlap)
        {
          *overlap = places;
          *turn = angle;
          *closest = (int) i + 1;
        }
      if (places >= BTL_MIN_OVERLAP)
        matches++;
    }
  return matches;
}

/* fp_tool notices that the print changed, and saves it. */
static void
btl_learn (FpPrint *print, GBytes *scan)
{
  g_autoptr(GVariant) known = btl_get_samples (print);
  g_autoptr(GPtrArray) samples = g_ptr_array_new_with_free_func ((GDestroyNotify) g_bytes_unref);
  gsize n = g_variant_n_children (known);

  for (gsize i = 0; i < n; i++)
    {
      g_autoptr(GVariant) child = g_variant_get_child_value (known, i);

      if (i == BTL_STAGES && n >= BTL_STAGES + BTL_LEARNED)
        continue;
      g_ptr_array_add (samples, g_variant_get_data_as_bytes (child));
    }
  /* The strongest features come first. */
  g_ptr_array_add (samples, g_bytes_new_from_bytes (scan, 0, MIN (g_bytes_get_size (scan),
                                                                  BTL_MAX_FEATURES * SIGFM_LITE_FEATURE_LEN)));
  btl_set_samples (print, samples);
}

/* Adds the touches of a short enrollment to a finger that is already known. */
gboolean
glance_fp_add_touches (FpPrint *known, FpPrint *touches)
{
  g_autoptr(GVariant) old = btl_get_samples (known);
  g_autoptr(GVariant) added = btl_get_samples (touches);

  if (!old || !added)
    return FALSE;
  for (gsize i = 0; i < g_variant_n_children (added); i++)
    {
      g_autoptr(GVariant) child = g_variant_get_child_value (added, i);
      g_autoptr(GBytes) sample = g_variant_get_data_as_bytes (child);

      btl_learn (known, sample);
    }
  return TRUE;
}

/* ---- capture ------------------------------------------------------------------- */

/* A finger that is still settling can be seen twice. Ignore the second time, but
 * only once, so that every other failed touch is reported and counted. */
static gboolean
btl_ignore_bounce (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  if (!self->bounce || self->bounce_ignored)
    {
      self->bounce_ignored = FALSE;
      return FALSE;
    }
  self->bounce_ignored = TRUE;
  fpi_ssm_jump_to_state (ssm, CAP_WAIT_SEND);
  return TRUE;
}

/* The reader signals a finger only when it lands, never while it rests: the next
 * signal is always a new touch, so there is no need to wait for it to lift. */
static void
btl_handle_image (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  FpDevice *dev = FP_DEVICE (self);
  gboolean enrolling = fpi_device_get_current_action (dev) == FPI_DEVICE_ACTION_ENROLL;
  g_autoptr(GBytes) sample = enrolling ?
                             btl_extract (self, BTL_MIN_ENROLL, BTL_MAX_FEATURES) :
                             btl_extract (self, BTL_MIN_FEATURES, SIGFM_LITE_MAX_FEATURES);
  GPtrArray *gallery = NULL;
  FpPrint *match = NULL;
  int matches = 0, overlap = 0, turn = 0, finger = 0, closest = 0;

  self->image_us = g_get_monotonic_time ();

  if (enrolling)
    {
      if (btl_ignore_bounce (self, ssm))
        return;
      if (sample)
        g_ptr_array_add (self->samples, g_steal_pointer (&sample));
      else
        {
          fpi_device_enroll_progress (dev, self->samples->len, NULL,
                                      fpi_device_retry_new (FP_DEVICE_RETRY_CENTER_FINGER));
          fpi_ssm_jump_to_state (ssm, CAP_WAIT_SEND);
          return;
        }
      fpi_device_enroll_progress (dev, self->samples->len, NULL, NULL);
      if (self->samples->len >= self->stages)
        fpi_ssm_mark_completed (ssm);
      else
        fpi_ssm_jump_to_state (ssm, CAP_WAIT_SEND);
      return;
    }

  fpi_device_get_identify_data (dev, &gallery);
  for (guint i = 0; sample && i < gallery->len && !match; i++)
    {
      int before = overlap;

      matches = btl_count_matches (g_ptr_array_index (gallery, i), sample, &overlap, &turn, &closest);
      if (overlap > before)
        finger = (int) i + 1;
      if (matches > 0)
        match = g_ptr_array_index (gallery, i);
    }

  if (!match && btl_ignore_bounce (self, ssm))
    return;
  if (match && matches < BTL_WELL_KNOWN && g_bytes_get_size (sample) >= BTL_MIN_ENROLL * SIGFM_LITE_FEATURE_LEN)
    btl_learn (match, sample);
  /* For the log of the app: numbers only, nothing about the finger itself. */
  g_object_set_data_full (G_OBJECT (dev), "empreinte-touch",
                          g_strdup_printf ("\"points\":%d,\"places\":%d,\"turn\":%d,\"finger\":%d,\"sample\":%d",
                                           sample ? (int) (g_bytes_get_size (sample) / SIGFM_LITE_FEATURE_LEN) : 0,
                                           overlap, turn, finger, closest), g_free);
  if (sample)
    fpi_device_identify_report (dev, match, NULL, NULL);
  else
    fpi_device_identify_report (dev, NULL, NULL,
                                fpi_device_retry_new (FP_DEVICE_RETRY_CENTER_FINGER));
  fpi_ssm_mark_completed (ssm);
}

/* The device answers B4/0 with an empty ack at once, and with a metadata frame
 * when a finger lands on the sensor. */
static gboolean
btl_is_finger_metadata (guint8 cmd, gsize dlen)
{
  return cmd == 0xB4 && dlen >= 9 && dlen < BTL_IMG_SIZE;
}

static int
btl_on_frame (FpiDeviceBetterlife347d *self, FpiSsm *ssm,
              guint8 cmd, const guint8 *data, gsize dlen)
{
  FpiDeviceAction action = fpi_device_get_current_action (FP_DEVICE (self));
  int state = fpi_ssm_get_cur_state (ssm);

  if (action == FPI_DEVICE_ACTION_OPEN)
    {
      if (state == OPEN_A0_READ && cmd == 0xA0)
        {
          fpi_ssm_next_state (ssm);
          return FRAME_DONE;
        }
      if (state == OPEN_A2_READ && cmd == 0xA2)
        {
          if (dlen >= 112 && btl_handshake_derive (self->hs, data, dlen, self->sess))
            fpi_ssm_mark_completed (ssm);
          else
            btl_open_retry (self, ssm);
          return FRAME_DONE;
        }
      return FRAME_IGNORE;
    }

  switch (state)
    {
    case CAP_WAIT_META:
      self->silent = 0;
      if (!btl_is_finger_metadata (cmd, dlen))
        return FRAME_IGNORE;
      self->bounce = self->image_us > 0 &&
                     g_get_monotonic_time () - self->image_us < BTL_BOUNCE_US;
      fpi_ssm_jump_to_state_delayed (ssm, CAP_IMG_SEND, BTL_SETTLE_MS);
      return FRAME_DONE;

    case CAP_IMG_READ:
      if (cmd != 0xB4 || dlen != BTL_IMG_SIZE)
        return FRAME_IGNORE;      /* late ack or metadata */
      memcpy (self->img, data, BTL_IMG_SIZE);
      btl_handle_image (self, ssm);
      return FRAME_DONE;

    default:
      return FRAME_IGNORE;
    }
}

static void
btl_on_timeout (FpiDeviceBetterlife347d *self, FpiSsm *ssm)
{
  if (fpi_device_get_current_action (FP_DEVICE (self)) == FPI_DEVICE_ACTION_OPEN)
    {
      btl_open_retry (self, ssm);
      return;
    }

  /* Waiting for a finger without any answer at all, or an image that never
   * came: ask again, but do not keep hammering a stuck sensor. */
  if ((self->rx_frames == 0 || fpi_ssm_get_cur_state (ssm) == CAP_IMG_READ) &&
      ++self->silent >= BTL_MAX_SILENT)
    {
      fpi_ssm_mark_failed (ssm, fpi_device_error_new_msg (FP_DEVICE_ERROR_PROTO,
                                                          "Betterlife sensor stopped answering "
                                                          "(shut the computer down completely to reset it)"));
      return;
    }
  fpi_ssm_jump_to_state (ssm, CAP_WAIT_SEND);
}

static void
btl_capture_ssm (FpiSsm *ssm, FpDevice *dev)
{
  static const guint8 zero[4] = { 0, 0, 0, 0 };
  /* The whole image in one request: split reads return garbage. */
  static const guint8 whole[4] = { BTL_IMG_SIZE & 0xff, BTL_IMG_SIZE >> 8, 0, 0 };
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);

  switch (fpi_ssm_get_cur_state (ssm))
    {
    case CAP_WAIT_SEND:
      btl_send (self, ssm, 0xB4, 0, zero, sizeof zero, TRUE);
      break;

    case CAP_WAIT_META:
      btl_read (self, ssm, BTL_WAIT_FINGER_MS);
      break;

    case CAP_IMG_SEND:
      btl_send (self, ssm, 0xB4, 1, whole, sizeof whole, TRUE);
      break;

    case CAP_IMG_READ:
      btl_read (self, ssm, BTL_IO_TIMEOUT);
      break;

    default:
      g_assert_not_reached ();
    }
}

static void
btl_enroll_done (FpiSsm *ssm, FpDevice *dev, GError *error)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);
  FpPrint *print = NULL;

  if (!error)
    {
      fpi_device_get_enroll_data (dev, &print);
      fpi_print_set_type (print, FPI_PRINT_RAW);
      fpi_print_set_device_stored (print, FALSE);
      btl_set_samples (print, self->samples);
      g_object_ref (print);
    }
  g_clear_pointer (&self->samples, g_ptr_array_unref);
  fpi_device_enroll_complete (dev, print, error);
}

static void
btl_dev_enroll (FpDevice *dev)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);

  self->silent = 0;
  self->samples = g_ptr_array_new_with_free_func ((GDestroyNotify) g_bytes_unref);
  self->stages = GPOINTER_TO_UINT (g_object_get_data (G_OBJECT (dev), "empreinte-stages"));
  if (self->stages == 0)
    self->stages = BTL_STAGES;
  fpi_ssm_start (fpi_ssm_new (dev, btl_capture_ssm, CAP_NUM_STATES), btl_enroll_done);
}

static void
btl_identify_done (FpiSsm *ssm, FpDevice *dev, GError *error)
{
  fpi_device_identify_complete (dev, error);
}

static void
btl_dev_identify (FpDevice *dev)
{
  FpiDeviceBetterlife347d *self = FPI_DEVICE_BETTERLIFE347D (dev);

  self->silent = 0;
  fpi_ssm_start (fpi_ssm_new (dev, btl_capture_ssm, CAP_NUM_STATES), btl_identify_done);
}

/* ---- registration --------------------------------------------------------------- */

static const FpIdEntry id_table[] = {
  { .vid = 0x347d, .pid = 0x0304, },
  { .vid = 0, .pid = 0, .driver_data = 0 },
};

static void
fpi_device_betterlife347d_init (FpiDeviceBetterlife347d *self)
{
}

static void
fpi_device_betterlife347d_class_init (FpiDeviceBetterlife347dClass *klass)
{
  FpDeviceClass *dev_class = FP_DEVICE_CLASS (klass);

  dev_class->id = FP_COMPONENT;
  dev_class->full_name = "Blestech Betterlife Fingerprint (347d:0304)";
  dev_class->type = FP_DEVICE_TYPE_USB;
  dev_class->id_table = id_table;
  dev_class->scan_type = FP_SCAN_TYPE_PRESS;
  dev_class->nr_enroll_stages = BTL_STAGES;
  /* The sensor detects the finger itself, waiting does not heat it up. */
  dev_class->temp_hot_seconds = -1;

  dev_class->open = btl_dev_open;
  dev_class->close = btl_dev_close;
  dev_class->enroll = btl_dev_enroll;
  /* verify is implemented by libfprint on top of identify */
  dev_class->identify = btl_dev_identify;

  fpi_device_class_auto_initialize_features (dev_class);
}
