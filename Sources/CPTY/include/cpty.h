#ifndef CPTY_H
#define CPTY_H
#include <sys/types.h>

/// Forks a child attached to a new pseudo terminal and execs `path`.
/// Returns the child pid (or -1) and stores the master fd in `master_fd`.
pid_t chell_spawn(const char *path, char *const argv[], char *const envp[],
                  const char *cwd, unsigned short rows, unsigned short cols,
                  int *master_fd);
int chell_set_size(int fd, unsigned short rows, unsigned short cols,
                   unsigned short xpix, unsigned short ypix);
/// 1 when the slave side has echo disabled while in canonical mode
/// (the classic signature of a password prompt).
int chell_is_password_mode(int fd);
pid_t chell_foreground_pgrp(int fd);
int chell_proc_name(pid_t pid, char *buf, int len);
int chell_proc_cwd(pid_t pid, char *buf, int len);
#endif
