// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Preloaded by tests/restore.py. Simulates a failing disk, or Ctrl+C at a
// chosen moment, when the program reads a path with the given ending.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int matches (int fd, const char *variable) {
    const char *end = getenv (variable);
    char link[64], path[PATH_MAX];
    if (!end) return 0;
    snprintf (link, sizeof link, "/proc/self/fd/%d", fd);
    ssize_t size = readlink (link, path, sizeof path);
    size_t len = strlen (end);
    return size >= (ssize_t) len && memcmp (path + size - len, end, len) == 0;
}

ssize_t read (int fd, void *buffer, size_t count) {
    static ssize_t (*real) (int, void *, size_t);
    if (!real) real = (ssize_t (*) (int, void *, size_t)) dlsym (RTLD_NEXT, "read");
    if (matches (fd, "FAIL_READ")) {
        errno = EIO;
        return -1;
    }
    if (matches (fd, "INTERRUPT_READ")) raise (SIGINT);
    return real (fd, buffer, count);
}

// Distributions build GLib with _FORTIFY_SOURCE, which can call this instead.
ssize_t __read_chk (int fd, void *buffer, size_t count, size_t size) {
    if (count > size) abort ();
    return read (fd, buffer, count);
}
