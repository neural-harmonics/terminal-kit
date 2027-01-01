#include "PTY.h"
#include <util.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <termios.h>
pid_t assistant_spawn_pty(int *master, const char *path, const char *folder, char *const args[]) {
    struct winsize size = {.ws_col = 80, .ws_row = 24};
    pid_t pid = forkpty(master, NULL, NULL, &size);
    if (pid == 0) {
        if (chdir(folder) == 0) {
            execv(path, args);
        }
        _exit(127);
    }
    return pid;
}
int assistant_resize_pty(int master, int cols, int rows) {
    struct winsize size = {.ws_col = cols, .ws_row = rows};
    return ioctl(master, TIOCSWINSZ, &size);
}

#include <libproc.h>
int terminal_child_pids(pid_t shell, pid_t *children, int bytes) {
    return proc_listchildpids(shell, children, bytes);
}
