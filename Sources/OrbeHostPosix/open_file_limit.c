#include "OrbeHostPosix.h"

#include <stdbool.h>

static const rlim_t raised_limit = 10240;

static struct rlimit original;
static bool is_raised = false;

void orbe_raise_open_file_limit(void) {
  if (is_raised || getrlimit(RLIMIT_NOFILE, &original) != 0) return;
  struct rlimit raised = original;
  raised.rlim_cur = original.rlim_max < raised_limit ? original.rlim_max : raised_limit;
  if (raised.rlim_cur <= original.rlim_cur) return;
  is_raised = setrlimit(RLIMIT_NOFILE, &raised) == 0;
}

void orbe_restore_open_file_limit(void) {
  if (is_raised) setrlimit(RLIMIT_NOFILE, &original);
}

rlim_t orbe_original_open_file_limit(void) {
  if (!is_raised) getrlimit(RLIMIT_NOFILE, &original);
  return original.rlim_cur;
}

void orbe_set_original_open_file_limit(rlim_t limit) {
  if (getrlimit(RLIMIT_NOFILE, &original) != 0) return;
  original.rlim_cur = limit;
  is_raised = true;
}
