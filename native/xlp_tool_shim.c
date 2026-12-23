// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.
/*
 * xlp_tool_shim.c
 *
 * Lightweight execv() flag filter for upstream swift.org
 * compiler binaries (swift-driver, swift-frontend, clang) running inside
 * XcodeLegacyPatcher's hybrid toolchain.
 *
 * Strips Apple-private flags that Xcode's SwiftBuild may emit even when
 * platform defaults disable them (because target-level build settings such as
 * SWIFT_EMIT_LOC_STRINGS = YES override platform defaults):
 *   - -emit-localized-strings
 *   - -emit-localized-strings-path <path>
 *   - -ivfsstatcache <path>
 *   - -Xcc -ivfsstatcache -Xcc <path>
 *
 * Preserves argv[0] intact so multi-call binaries (swiftc vs swift, clang++ vs
 * clang) and relative toolchain resource-dir resolution behave identically to
 * the real binary.
 */

#include <limits.h>
#include <mach-o/dyld.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef XLP_REAL_BIN_NAME
#error "XLP_REAL_BIN_NAME must be defined at compile time"
#endif

static bool resolve_real_binary(char *out_path, size_t out_size) {
    uint32_t sz = 0;
    _NSGetExecutablePath(NULL, &sz);
    char *raw = (char *)malloc(sz + 1);
    if (!raw) return false;
    if (_NSGetExecutablePath(raw, &sz) != 0) {
        free(raw);
        return false;
    }

    char resolved[PATH_MAX];
    const char *base = realpath(raw, resolved) ? resolved : raw;
    const char *slash = strrchr(base, '/');
    if (!slash) {
        free(raw);
        return false;
    }

    size_t dir_len = (size_t)(slash - base);
    int n = snprintf(out_path, out_size, "%.*s/%s", (int)dir_len, base, XLP_REAL_BIN_NAME);
    free(raw);
    return n > 0 && (size_t)n < out_size;
}

int main(int argc, char **argv) {
    char real_bin[PATH_MAX];
    if (!resolve_real_binary(real_bin, sizeof(real_bin))) {
        fprintf(stderr, "xlp_tool_shim: failed to resolve %s\n", XLP_REAL_BIN_NAME);
        return 127;
    }

    char **filtered = (char **)calloc((size_t)argc + 1, sizeof(char *));
    if (!filtered) return 127;

    int out = 0;
    filtered[out++] = argv[0];

    for (int i = 1; i < argc; i++) {
        const char *arg = argv[i];

        /* 0-argument Apple-private flags */
        if (strcmp(arg, "-emit-localized-strings") == 0) {
            continue;
        }

        /* 1-argument Apple-private flags */
        if (strcmp(arg, "-emit-localized-strings-path") == 0 ||
            strcmp(arg, "-ivfsstatcache") == 0) {
            if (i + 1 < argc) i++;
            continue;
        }

        /* -Xcc -ivfsstatcache -Xcc <path> forwarded through swift-driver/swift-frontend */
        if (strcmp(arg, "-Xcc") == 0 && i + 1 < argc &&
            strcmp(argv[i + 1], "-ivfsstatcache") == 0) {
            i++; /* skip -ivfsstatcache */
            if (i + 2 < argc && strcmp(argv[i + 1], "-Xcc") == 0) {
                i += 2; /* skip -Xcc <path> */
            } else if (i + 1 < argc) {
                i++; /* skip <path> */
            }
            continue;
        }

        filtered[out++] = argv[i];
    }
    filtered[out] = NULL;

    execv(real_bin, filtered);
    perror("xlp_tool_shim: execv failed");
    free(filtered);
    return 127;
}
