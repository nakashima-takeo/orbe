#include "OrbePtySpawn.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

static pthread_mutex_t spawn_lock = PTHREAD_MUTEX_INITIALIZER;

static int open_pty(const struct winsize *size, int *master, int *slave) {
  struct winsize initial = *size;
  if (openpty(master, slave, NULL, NULL, &initial) != 0) return -1;

  struct termios attributes;
  if (fcntl(*master, F_SETFD, FD_CLOEXEC) == 0 && fcntl(*slave, F_SETFD, FD_CLOEXEC) == 0 &&
      tcgetattr(*master, &attributes) == 0) {
    attributes.c_iflag |= IUTF8;
    if (tcsetattr(*master, TCSANOW, &attributes) == 0) return 0;
  }

  int failure = errno;
  close(*master);
  close(*slave);
  errno = failure;
  return -1;
}

static void write_text(const char *text) { write(STDERR_FILENO, text, strlen(text)); }

// fork の後の子プロセスで呼べるのは、非同期シグナル安全な関数だけ。
static _Noreturn void run_child(int slave, char *const *argv, char *const *envp, const char *cwd) {
  for (int fd = STDIN_FILENO; fd <= STDERR_FILENO; fd++) {
    if (fd == slave) {
      fcntl(fd, F_SETFD, 0);
    } else {
      dup2(slave, fd);
    }
  }
  if (cwd != NULL) chdir(cwd);

  struct sigaction action = {.sa_handler = SIG_DFL};
  for (int number = 1; number < NSIG; number++) sigaction(number, &action, NULL);
  sigset_t none;
  sigemptyset(&none);
  sigprocmask(SIG_SETMASK, &none, NULL);

  setsid();
  ioctl(STDIN_FILENO, TIOCSCTTY, 0);

  execve(argv[0], argv, envp);
  int failure = errno;
  write_text(argv[0]);
  write_text(": ");
  write_text(failure > 0 && failure < sys_nerr ? sys_errlist[failure] : "exec failed");
  write_text("\n");
  _exit(1);
}

pid_t orbe_pty_spawn(const struct winsize *size, char *const *argv, char *const *envp,
                     const char *cwd, int *master_out) {
  // 2 つの端末を同時に起動しても、片方の PTY がもう片方のシェルに渡らないようにする。
  pthread_mutex_lock(&spawn_lock);
  int master;
  int slave;
  pid_t pid = -1;
  int failure = 0;
  if (open_pty(size, &master, &slave) == 0) {
    pid = fork();
    if (pid == 0) run_child(slave, argv, envp, cwd);
    failure = errno;
    close(slave);
    if (pid < 0) {
      close(master);
    } else {
      *master_out = master;
    }
  } else {
    failure = errno;
  }
  pthread_mutex_unlock(&spawn_lock);
  if (pid < 0) errno = failure;
  return pid;
}
