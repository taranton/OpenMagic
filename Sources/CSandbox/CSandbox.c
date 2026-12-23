#include "CSandbox.h"
#include <dlfcn.h>
#include <stddef.h>

// Part of macOS (libsystem_sandbox) without a public header; browsers use it too. Takes a variable
// number of arguments, which Swift cannot call. Looked up by name: without it, only the wider clean-up is lost.
typedef int (*check_fn)(pid_t, const char *, int, ...);

int magic_may_look_up(pid_t pid, const char *name) {
    static check_fn check;
    static const int *quiet;
    if (!check) {
        quiet = dlsym(RTLD_DEFAULT, "SANDBOX_CHECK_NO_REPORT");
        check = (check_fn)dlsym(RTLD_DEFAULT, "sandbox_check");
    }
    if (!check) return -1;
    int r = check(pid, "mach-lookup", 2 /* global name */ | (quiet ? *quiet : 0), name);
    return r == 0 ? 1 : r == 1 ? 0 : -1;
}
