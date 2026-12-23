#pragma once
#include <sys/types.h>
/// 1 when the sandbox of this process lets it look up the system service `name` (it need not
/// exist), 0 when not, -1 when that cannot be asked.
int magic_may_look_up(pid_t pid, const char *name);
