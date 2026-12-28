#ifndef ORBE_HOST_POSIX_H
#define ORBE_HOST_POSIX_H

#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/types.h>

pid_t orbe_pty_spawn(const struct winsize *size, char *const *argv, char *const *envp,
                     const char *cwd, int *master_out);

int orbe_shared_memory_open(const char *name);

void orbe_raise_open_file_limit(void);
void orbe_restore_open_file_limit(void);
rlim_t orbe_original_open_file_limit(void);
void orbe_set_original_open_file_limit(rlim_t limit);

#endif
