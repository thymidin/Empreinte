/* Asks the sudo module for one authentication, without sudo. Usage: pam_driver <service> <user> */
#include <security/pam_appl.h>
#include <stdio.h>
#include <stdlib.h>

static int
talk (int n, const struct pam_message **messages, struct pam_response **answers, void *data)
{
  (void) data;
  for (int i = 0; i < n; i++)
    printf ("[%d] %s\n", messages[i]->msg_style, messages[i]->msg);
  fflush (stdout);
  *answers = calloc ((size_t) n, sizeof **answers);
  return *answers ? PAM_SUCCESS : PAM_BUF_ERR;
}

int
main (int argc, char **argv)
{
  struct pam_conv conversation = { talk, NULL };
  pam_handle_t *pamh = NULL;
  int result;

  if (argc != 3 || pam_start (argv[1], argv[2], &conversation, &pamh) != PAM_SUCCESS)
    return 2;
  result = pam_authenticate (pamh, PAM_SILENT);
  printf ("=> %s\n", result == PAM_SUCCESS ? "accepted" : pam_strerror (pamh, result));
  pam_end (pamh, result);
  return result == PAM_SUCCESS ? 0 : 1;
}
