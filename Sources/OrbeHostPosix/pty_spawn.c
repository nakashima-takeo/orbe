#include "OrbeHostPosix.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

struct exec_options {
  posix_spawnattr_t attributes;
  posix_spawn_file_actions_t files;
};

static int inherit_only_standard_files(struct exec_options *options) {
  int failure = posix_spawnattr_setflags(&options->attributes,
                                         POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT);
  for (int fd = STDIN_FILENO; failure == 0 && fd <= STDERR_FILENO; fd++) {
    failure = posix_spawn_file_actions_addinherit_np(&options->files, fd);
  }
  return failure;
}

static void destroy_exec_options(struct exec_options *options) {
  posix_spawn_file_actions_destroy(&options->files);
  posix_spawnattr_destroy(&options->attributes);
}

static int init_exec_options(struct exec_options *options) {
  int failure = posix_spawnattr_init(&options->attributes);
  if (failure != 0) return failure;
  failure = posix_spawn_file_actions_init(&options->files);
  if (failure != 0) {
    posix_spawnattr_destroy(&options->attributes);
    return failure;
  }
  failure = inherit_only_standard_files(options);
  if (failure != 0) destroy_exec_options(options);
  return failure;
}

static int allocate_pty(struct winsize *size, int *master, int *slave) {
  // PTY を同時に開くと、macOS は番号の取り合いに負けた側の分を開き直し、10 回で諦めて EREDRIVEOPEN（公開のヘッダーに無い値）を返す。
  static const int lost_race = -6;
  static pthread_mutex_t turn = PTHREAD_MUTEX_INITIALIZER;
  pthread_mutex_lock(&turn);
  int result = openpty(master, slave, NULL, NULL, size);
  // ほかのプロセスとの取り合いは避けられない。続けて負けても待たせすぎないよう、開き直しは 3 回までにし、開き直しても直らないほかのエラーでは試さない。
  for (int retries = 0; result != 0 && errno == lost_race && retries < 3; retries++) {
    result = openpty(master, slave, NULL, NULL, size);
  }
  int failure = errno;
  pthread_mutex_unlock(&turn);
  errno = failure;
  return result;
}

static int open_pty(const struct winsize *size, int *master, int *slave) {
  struct winsize initial = *size;
  if (allocate_pty(&initial, master, slave) != 0) return -1;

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

// macOS は、/dev/tty を一度も開いていないセッションの未読の出力を、終了の約 0.6 秒後に捨てる。
static void keep_output_until_read(void) {
  int terminal = open("/dev/tty", O_RDWR);
  if (terminal >= 0) close(terminal);
}

static void write_text(const char *text) { write(STDERR_FILENO, text, strlen(text)); }

// fork の後に呼べるのは、メモリ確保もロックもしない関数だけ。posix_spawn は、指定が fork の前にそろっていれば、Darwin ではシステムコールをそのまま呼ぶ。
static _Noreturn void run_child(int slave, char *const *argv, char *const *envp, const char *cwd,
                                const struct exec_options *options) {
  for (int fd = STDIN_FILENO; fd <= STDERR_FILENO; fd++) {
    if (fd == slave) {
      // FD_CLOEXEC が付いたままだと、POSIX_SPAWN_SETEXEC での引き継ぎは EBADF で失敗する。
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
  keep_output_until_read();
  // 元の上限より多くのファイルを開いていると、下げた後は /dev/tty を開けない。
  orbe_restore_open_file_limit();

  int failure =
      posix_spawn(NULL, argv[0], &options->files, &options->attributes, argv, envp);
  write_text(argv[0]);
  write_text(": ");
  write_text(failure > 0 && failure < sys_nerr ? sys_errlist[failure] : "exec failed");
  write_text("\n");
  _exit(1);
}

pid_t orbe_pty_spawn(const struct winsize *size, char *const *argv, char *const *envp,
                     const char *cwd, int *master_out) {
  struct exec_options options;
  int failure = init_exec_options(&options);
  if (failure != 0) {
    errno = failure;
    return -1;
  }

  int master;
  int slave;
  pid_t pid = -1;
  if (open_pty(size, &master, &slave) == 0) {
    pid = fork();
    if (pid == 0) run_child(slave, argv, envp, cwd, &options);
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
  destroy_exec_options(&options);
  if (pid < 0) errno = failure;
  return pid;
}
