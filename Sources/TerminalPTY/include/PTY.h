#include <sys/types.h>
pid_t assistant_spawn_pty(int *master, const char *path, const char *folder, char *const args[]);
int assistant_resize_pty(int master, int cols, int rows);
int terminal_child_pids(pid_t shell, pid_t *children, int bytes);
