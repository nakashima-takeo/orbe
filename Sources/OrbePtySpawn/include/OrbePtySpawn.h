#ifndef ORBE_PTY_SPAWN_H
#define ORBE_PTY_SPAWN_H

#include <sys/ioctl.h>
#include <sys/types.h>

pid_t orbe_pty_spawn(const struct winsize *size, char *const *argv, char *const *envp,
                     const char *cwd, int *master_out);

#endif
