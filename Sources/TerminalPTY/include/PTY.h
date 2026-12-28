#include <sys/types.h>
pid_t assistant_spawn_pty(int *master, const char *path, const char *folder, char *const args[]);
int assistant_resize_pty(int master, int cols, int rows);
