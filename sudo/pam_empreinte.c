/*
 * pam_empreinte.c - lets sudo accept an enrolled finger.
 *
 * Reworked from pam_cvfp.c of Hackintosh-Windows-Hello-Support (MIT, see LICENSE).
 *
 *  - Runs only the root-owned fp_tool next to its root-owned library, with an
 *    empty environment, and compares only with the root-owned copy of the fingers.
 *  - Any doubt means "not available": sudo then asks for the password as usual.
 */

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <syslog.h>
#include <unistd.h>

#ifndef PAM_EXTERN
#define PAM_EXTERN
#endif
#ifndef TOOL_DIR
#define TOOL_DIR  "/usr/local/libexec/empreinte"
#endif
#ifndef STORE_DIR
#define STORE_DIR "/Library/Application Support/Empreinte"
#endif
#define TOOL    TOOL_DIR "/fp_tool"
#define LIBRARY TOOL_DIR "/libfprint-2.2.dylib"

static int
is_safe_name (const char *s)
{
  size_t n = 0;

  if (!s || !s[0] || s[0] == '.')
    return 0;
  for (; s[n]; n++)
    if (n >= 63 || !(isalnum ((unsigned char) s[n]) || strchr ("_.-", s[n])))
      return 0;
  return 1;
}

/* Owned by root, not a link, and without any of the forbidden permissions. */
static int
is_root_owned (const char *path, mode_t type, mode_t forbidden)
{
  struct stat st;

  return lstat (path, &st) == 0 && (st.st_mode & S_IFMT) == type &&
         st.st_uid == 0 && (st.st_mode & forbidden) == 0;
}

static int
is_french (void)
{
  const char *l = getenv ("LC_ALL");

  if (!l || !l[0])
    l = getenv ("LANG");
  return l && strncmp (l, "fr", 2) == 0;
}

static void
say (pam_handle_t *pamh, const char *text)
{
  const void *item = NULL;
  const struct pam_conv *conv;
  struct pam_message msg;
  const struct pam_message *msgs = &msg;
  struct pam_response *resp = NULL;

  if (pam_get_item (pamh, PAM_CONV, &item) != PAM_SUCCESS || !item)
    return;
  conv = item;
  msg.msg_style = PAM_TEXT_INFO;
  msg.msg = (char *) text;
  if (conv->conv && conv->conv (1, &msgs, &resp, conv->appdata_ptr) == PAM_SUCCESS && resp)
    {
      free (resp->resp);
      free (resp);
    }
}

/* Waits for the tool. Return in the terminal means "I'd rather type my password". */
static int
wait_for (pid_t pid)
{
  int tty = open ("/dev/tty", O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  int status = 0, skipped = 0;

  for (;;)
    {
      pid_t r = waitpid (pid, &status, WNOHANG);

      if (r == pid)
        break;
      if (r < 0 && errno != EINTR)
        {
          status = -1;
          break;
        }
      if (tty >= 0 && !skipped)
        {
          struct pollfd p = { .fd = tty, .events = POLLIN };
          char line[256];

          if (poll (&p, 1, 100) > 0)
            {
              ssize_t n = read (tty, line, sizeof line);

              if (n > 0 && memchr (line, '\n', (size_t) n))
                {
                  skipped = 1;
                  kill (pid, SIGTERM);
                }
              else if (n <= 0)
                {
                  close (tty);
                  tty = -1;
                }
              memset (line, 0, sizeof line);
            }
        }
      else
        {
          usleep (50000);
        }
    }
  if (tty >= 0)
    close (tty);
  if (skipped)
    return 1;
  return status != -1 && WIFEXITED (status) ? WEXITSTATUS (status) : 1;
}

static int
run_tool (const char *user, const char *store, int seconds)
{
  char timeout[16];
  pid_t pid;

  snprintf (timeout, sizeof timeout, "%d", seconds);
  pid = fork ();
  if (pid < 0)
    return -1;
  if (pid == 0)
    {
      char *const env[] = { "PATH=/usr/bin:/bin", "HOME=/var/empty", NULL };
      int null = open ("/dev/null", O_RDWR);

      if (null >= 0)
        {
          dup2 (null, 0);
          dup2 (null, 1);
          dup2 (null, 2);
        }
      /* sudo authenticates with the caller as real user and root as effective user only.
       * A program started that way is treated as set-user-ID: be root for good. */
      if (geteuid () == 0 && (setgid (0) != 0 || setuid (0) != 0))
        _exit (127);
      execle (TOOL, "fp_tool", "verify", "--user", user, "--store", store, "--root-only",
              "--max-attempts", "3", "--timeout", timeout, (char *) NULL, env);
      _exit (127);
    }
  return wait_for (pid);
}

PAM_EXTERN int
pam_sm_authenticate (pam_handle_t *pamh, int flags, int argc, const char **argv)
{
  const char *user = NULL;
  char store[512];
  int seconds = 10, code, fr = is_french ();

  if (pam_get_user (pamh, &user, NULL) != PAM_SUCCESS || !is_safe_name (user))
    return PAM_AUTHINFO_UNAVAIL;
  if (argc > 0 && argv[0])
    {
      int wanted = atoi (argv[0]);
      if (wanted >= 3 && wanted <= 60)
        seconds = wanted;
    }

  if (snprintf (store, sizeof store, "%s/%s.json", STORE_DIR, user) >= (int) sizeof store ||
      !is_root_owned (TOOL_DIR, S_IFDIR, 0022) || !is_root_owned (TOOL, S_IFREG, 0022) ||
      !is_root_owned (LIBRARY, S_IFREG, 0022) || !is_root_owned (STORE_DIR, S_IFDIR, 0077) ||
      !is_root_owned (store, S_IFREG, 0077))
    return PAM_AUTHINFO_UNAVAIL;

  /* sudo always passes PAM_SILENT, but shows what a module says. Without this line
   * it would look frozen, so say it anyway. */
  (void) flags;
  say (pamh, fr ? "Posez le doigt sur le lecteur (ou Entrée pour taper le mot de passe)."
                : "Touch the fingerprint reader (or press Return to type your password).");

  code = run_tool (user, store, seconds);
  if (code == 0)
    {
      syslog (LOG_INFO, "pam_empreinte: %s recognised", user);
      return PAM_SUCCESS;
    }
  return code == 1 ? PAM_AUTH_ERR : PAM_AUTHINFO_UNAVAIL;
}

PAM_EXTERN int
pam_sm_setcred (pam_handle_t *pamh, int flags, int argc, const char **argv)
{
  (void) pamh; (void) flags; (void) argc; (void) argv;
  return PAM_SUCCESS;
}
