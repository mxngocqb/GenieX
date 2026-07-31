/*
 * libgeniex-affinity-guard.so — LD_PRELOAD shim for GenieX on Qualcomm QCS8550.
 *
 * The llama.cpp threadpool inside the GenieX container pins its worker threads to
 * specific cores. The Android 5.15 kernel on this board rejects those calls (the
 * cpuset cgroup the container lands in does not permit the requested mask), and the
 * runtime treats the failure as fatal — inference dies or hangs before the HTP
 * backend is ever reached.
 *
 * This shim reports success for the pinning calls without performing them, so the
 * threadpool runs unpinned and the kernel scheduler places threads itself. Query
 * calls (sched_getaffinity, pthread_getaffinity_np) are deliberately NOT intercepted,
 * so the runtime still sees the true CPU count.
 *
 * Build (on the device, host toolchain — glibc 2.35 symbols load fine into the
 * container's glibc 2.39):
 *   gcc -shared -fPIC -O2 -Wall -o libgeniex-affinity-guard.so geniex-affinity-guard.c
 *
 * Set GENIEX_AFFINITY_GUARD_LOG=1 to trace neutralised calls on stderr.
 */

#define _GNU_SOURCE
#include <pthread.h>
#include <sched.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int guard_log_enabled(void)
{
    /* Cached so the getenv() cost is not paid per intercepted call. */
    static int cached = -1;

    if (cached < 0) {
        const char *value = getenv("GENIEX_AFFINITY_GUARD_LOG");
        cached = (value != NULL && value[0] != '\0' && strcmp(value, "0") != 0) ? 1 : 0;
    }
    return cached;
}

static void guard_log(const char *fn)
{
    if (!guard_log_enabled()) {
        return;
    }
    /* Single write() to keep the line intact when many threads start at once. */
    char line[160];
    int n = snprintf(line, sizeof(line),
                     "level=DEBUG component=geniex-affinity-guard event=neutralised call=%s pid=%d\n",
                     fn, (int)getpid());
    if (n > 0) {
        ssize_t ignored = write(STDERR_FILENO, line, (size_t)n);
        (void)ignored;
    }
}

/* sched_setaffinity(2): 0 on success, -1 + errno on failure. */
int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask)
{
    (void)pid;
    (void)cpusetsize;
    (void)mask;
    guard_log("sched_setaffinity");
    return 0;
}

/* pthread_setaffinity_np(3): returns an errno value, 0 on success. */
int pthread_setaffinity_np(pthread_t thread, size_t cpusetsize, const cpu_set_t *mask)
{
    (void)thread;
    (void)cpusetsize;
    (void)mask;
    guard_log("pthread_setaffinity_np");
    return 0;
}

/* pthread_attr_setaffinity_np(3): returns an errno value, 0 on success. */
int pthread_attr_setaffinity_np(pthread_attr_t *attr, size_t cpusetsize, const cpu_set_t *mask)
{
    (void)attr;
    (void)cpusetsize;
    (void)mask;
    guard_log("pthread_attr_setaffinity_np");
    return 0;
}
