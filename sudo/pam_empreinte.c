/*
 * pam_empreinte.c - lets sudo accept an enrolled finger.
 *
 * Reworked from pam_cvfp.c of Hackintosh-Windows-Hello-Support (MIT, see LICENSE).
 *
 *  - Runs only the root-owned fp_tool next to its root-owned library, with an
 *    empty environment, and compares only with the root-owned copy of the fingers.
 *  - Any doubt means "not available": sudo then asks for the password as usual.
 *  - Tells the Empreinte app what happens, so that it can show it. The app can only
 *    answer "use the password": it has no say in whether the finger is accepted.
 */

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <notify.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <utmpx.h>

#ifndef PAM_EXTERN
#define PAM_EXTERN
#endif
#ifndef TOOL_DIR
#define TOOL_DIR  "/usr/local/libexec/empreinte"
#endif
#ifndef STORE_DIR
#define STORE_DIR "/Library/Application Support/Empreinte"
#endif
#define NOTICE    "io.github.thymidin.empreinte.sudo"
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

/* Whether the terminal belongs to a session opened from another computer, over ssh for
 * example: the reader is here, but the person typing is not. sudo hides SSH_CONNECTION. */
static int
is_remote (pam_handle_t *pamh)
{
  const void *item = NULL;
  const char *tty;
  struct utmpx wanted, *found;
  int remote;

  if (pam_get_item (pamh, PAM_TTY, &item) != PAM_SUCCESS || !item)
    return 0;
  tty = item;
  if (strncmp (tty, "/dev/", 5) == 0)
    tty += 5;
  memset (&wanted, 0, sizeof wanted);
  strncpy (wanted.ut_line, tty, sizeof wanted.ut_line - 1);
  setutxent ();
  found = getutxline (&wanted);
  remote = found && found->ut_host[0] != '\0';
  endutxent ();
  return remote;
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

static void
notice_name (char *name, size_t size, uid_t uid, const char *event)
{
  snprintf (name, size, NOTICE ".%u.%s", (unsigned) uid, event);
}

static void
tell (uid_t uid, const char *event)
{
  char name[96];

  notice_name (name, sizeof name, uid, event);
  notify_post (name);
}

typedef struct
{
  int fd;
  uid_t uid;
  int listening;
  size_t used;
  char line[512];
} Report;

/* Reads what the tool reports, one JSON object per line. */
static void
read_report (Report *r)
{
  char c;
  ssize_t n;

  while (r->fd >= 0 && (n = read (r->fd, &c, 1)) != 0)
    {
      if (n < 0)
        {
          if (errno == EINTR)
            continue;
          if (errno == EAGAIN)
            return;
          break;
        }
      if (c != '\n')
        {
          if (r->used < sizeof r->line - 1)
            r->line[r->used++] = c;
          continue;
        }
      r->line[r->used] = '\0';
      r->used = 0;
      if (strstr (r->line, "\"listening\""))
        r->listening = 1;
      else if (strstr (r->line, "\"no_match_scan\""))
        tell (r->uid, "wrong");
      /* "no_match" only repeats the scan reported above. */
      else if (strstr (r->line, "\"retry\"") && !strstr (r->line, "\"no_match\""))
        tell (r->uid, "unclear");
    }
  if (r->fd >= 0)
    close (r->fd);
  r->fd = -1;
}

/* Waits for the tool. Return in the terminal, or the button in the app's window, means
 * "I'd rather type my password". */
static int
wait_for (pid_t pid, int output, uid_t uid)
{
  Report report = { .fd = output, .uid = uid };
  int tty = open ("/dev/tty", O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  int status = 0, skipped = 0, token = -1, asked = 0;
  time_t told = 0;
  char name[96];

  notice_name (name, sizeof name, uid, "password");
  if (notify_register_check (name, &token) != NOTIFY_STATUS_OK)
    token = -1;
  else
    notify_check (token, &asked); /* the first check always says yes */

  for (;;)
    {
      /* Not poll(): on macOS it does not work with terminals. */
      struct timeval delay = { .tv_usec = 100000 };
      struct timespec now;
      fd_set ready;
      int top = -1;
      pid_t r = waitpid (pid, &status, WNOHANG);

      if (r == pid)
        break;
      if (r < 0 && errno != EINTR)
        {
          status = -1;
          break;
        }

      FD_ZERO (&ready);
      if (tty >= 0 && tty < FD_SETSIZE && !skipped)
        {
          FD_SET (tty, &ready);
          top = tty;
        }
      if (report.fd >= 0 && report.fd < FD_SETSIZE)
        {
          FD_SET (report.fd, &ready);
          if (report.fd > top)
            top = report.fd;
        }
      if (select (top + 1, &ready, NULL, NULL, &delay) < 0)
        {
          FD_ZERO (&ready);
          usleep (50000);
        }

      if (tty >= 0 && !skipped && FD_ISSET (tty, &ready))
        {
          char line[256];
          ssize_t n = read (tty, line, sizeof line);

          if (n > 0 && memchr (line, '\n', (size_t) n))
            skipped = 1;
          else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR))
            {
              close (tty);
              tty = -1;
            }
          memset (line, 0, sizeof line);
        }
      read_report (&report);

      asked = 0;
      if (token >= 0 && !skipped && report.listening &&
          notify_check (token, &asked) == NOTIFY_STATUS_OK && asked)
        skipped = 1;
      if (skipped == 1)
        {
          skipped = 2;
          kill (pid, SIGTERM);
          tell (uid, "ended");
        }

      /* Repeated every second: the app closes its window when it stops hearing from here,
       * for example after Control-C. */
      clock_gettime (CLOCK_MONOTONIC, &now);
      if (report.listening && !skipped && now.tv_sec != told)
        {
          told = now.tv_sec;
          tell (uid, "waiting");
        }
    }

  read_report (&report);
  if (report.fd >= 0)
    close (report.fd);
  if (token >= 0)
    notify_cancel (token);
  if (tty >= 0)
    close (tty);
  status = !skipped && status != -1 && WIFEXITED (status) ? WEXITSTATUS (status) : 1;
  tell (uid, status == 0 ? "accepted" : "ended");
  return status;
}

static int
run_tool (const char *user, uid_t uid, const char *store, int seconds)
{
  char timeout[16];
  int report[2];
  pid_t pid;

  snprintf (timeout, sizeof timeout, "%d", seconds);
  /* The app may be listening to the reader for its own actions: it leaves it now. */
  tell (uid, "opening");
  if (pipe (report) != 0)
    return -1;
  pid = fork ();
  if (pid < 0)
    {
      close (report[0]);
      close (report[1]);
      return -1;
    }
  if (pid == 0)
    {
      char *const env[] = { "PATH=/usr/bin:/bin", "HOME=/var/empty", NULL };
      int null = open ("/dev/null", O_RDWR);

      if (null >= 0)
        {
          dup2 (null, 0);
          dup2 (null, 2);
        }
      dup2 (report[1], 1);
      close (report[0]);
      if (report[1] > 2)
        close (report[1]);
      /* sudo authenticates with the caller as real user and root as effective user only.
       * A program started that way is treated as set-user-ID: be root for good. */
      if (geteuid () == 0 && (setgid (0) != 0 || setuid (0) != 0))
        _exit (127);
      execle (TOOL, "fp_tool", "verify", "--user", user, "--store", store, "--root-only",
              "--max-attempts", "3", "--timeout", timeout, "--json", (char *) NULL, env);
      _exit (127);
    }
  close (report[1]);
  fcntl (report[0], F_SETFD, FD_CLOEXEC);
  fcntl (report[0], F_SETFL, O_NONBLOCK);
  return wait_for (pid, report[0], uid);
}

PAM_EXTERN int
pam_sm_authenticate (pam_handle_t *pamh, int flags, int argc, const char **argv)
{
  const char *user = NULL;
  const struct passwd *account;
  char store[512];
  uid_t uid;
  int seconds = 10, code, fr = is_french ();

  if (pam_get_user (pamh, &user, NULL) != PAM_SUCCESS || !is_safe_name (user))
    return PAM_AUTHINFO_UNAVAIL;
  account = getpwnam (user);
  if (!account || is_remote (pamh))
    return PAM_AUTHINFO_UNAVAIL;
  uid = account->pw_uid;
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

  code = run_tool (user, uid, store, seconds);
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
