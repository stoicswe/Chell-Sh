#include "cpty.h"
#include <util.h>
#include <unistd.h>
#include <signal.h>
#include <termios.h>
#include <sys/ioctl.h>
#include <string.h>
#include <fcntl.h>
#include <libproc.h>
#include <sys/proc_info.h>

pid_t chell_spawn(const char *path, char *const argv[], char *const envp[],
                  const char *cwd, unsigned short rows, unsigned short cols,
                  int *master_fd) {
    struct termios t;
    memset(&t, 0, sizeof(t));
    t.c_iflag = ICRNL | IXON | IXANY | IMAXBEL | BRKINT | IUTF8;
    t.c_oflag = OPOST | ONLCR;
    t.c_cflag = CREAD | CS8 | HUPCL;
    t.c_lflag = ICANON | ISIG | IEXTEN | ECHO | ECHOE | ECHOK | ECHOKE | ECHOCTL;
    t.c_cc[VEOF] = 4;  t.c_cc[VEOL] = 255; t.c_cc[VEOL2] = 255;
    t.c_cc[VERASE] = 0x7f; t.c_cc[VWERASE] = 23; t.c_cc[VKILL] = 21;
    t.c_cc[VREPRINT] = 18; t.c_cc[VINTR] = 3; t.c_cc[VQUIT] = 0x1c;
    t.c_cc[VSUSP] = 26; t.c_cc[VDSUSP] = 25; t.c_cc[VSTART] = 17;
    t.c_cc[VSTOP] = 19; t.c_cc[VLNEXT] = 22; t.c_cc[VDISCARD] = 15;
    t.c_cc[VMIN] = 1; t.c_cc[VTIME] = 0; t.c_cc[VSTATUS] = 20;
    cfsetispeed(&t, B38400); cfsetospeed(&t, B38400);

    struct winsize ws = { rows, cols, 0, 0 };
    int fd = -1;
    pid_t pid = forkpty(&fd, NULL, &t, &ws);
    if (pid < 0) return -1;
    if (pid == 0) {
        /* child: only async-signal-safe calls from here on */
        sigset_t all; sigemptyset(&all); sigprocmask(SIG_SETMASK, &all, NULL);
        for (int s = 1; s < NSIG; s++) signal(s, SIG_DFL);
        if (cwd && chdir(cwd) != 0) { const char *h = NULL; (void)h; }
        execve(path, argv, envp);
        _exit(127);
    }
    int flags = fcntl(fd, F_GETFD);
    fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
    *master_fd = fd;
    return pid;
}

int chell_set_size(int fd, unsigned short rows, unsigned short cols,
                   unsigned short xpix, unsigned short ypix) {
    struct winsize ws = { rows, cols, xpix, ypix };
    return ioctl(fd, TIOCSWINSZ, &ws);
}

int chell_is_password_mode(int fd) {
    struct termios t;
    if (tcgetattr(fd, &t) != 0) return 0;
    return ((t.c_lflag & ECHO) == 0) && ((t.c_lflag & ICANON) != 0);
}

pid_t chell_foreground_pgrp(int fd) { return tcgetpgrp(fd); }

int chell_proc_name(pid_t pid, char *buf, int len) {
    return proc_name(pid, buf, (uint32_t)len);
}

int chell_proc_cwd(pid_t pid, char *buf, int len) {
    struct proc_vnodepathinfo info;
    int r = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info));
    if (r <= 0) return 0;
    strlcpy(buf, info.pvi_cdir.vip_path, (size_t)len);
    return 1;
}
