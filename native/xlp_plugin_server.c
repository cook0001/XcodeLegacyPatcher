// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.
/*
 * xlp_plugin_server.c
 *
 * In-process Swift compiler plugin server adapter for XcodeLegacyPatcher.
 *
 * swift-frontend launches external plugin servers under a macOS Seatbelt
 * sandbox that restricts fork/exec and non-system frameworks. Linking
 * Xcode 26.x's libSwiftInProcPluginServer.dylib directly keeps all Apple
 * x86_64 macro plugins (SwiftUIMacros, SwiftDataMacros, FoundationMacros,
 * PreviewsMacros, AppIntentsMacros, etc.) running in-process under their
 * matching SwiftSyntax ABI while adapting 26.x -> 27.x expansion drift.
 */

#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Returns false on success, true on error. Allocates *output via malloc. */
extern bool swift_inproc_plugins_handle_message(
    const uint8_t *input,
    intptr_t input_len,
    uint8_t **output,
    intptr_t *output_len
);

static int read_exact(int fd, void *buf, size_t n) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < n) {
        ssize_t r = read(fd, p + got, n - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return 0;
        got += (size_t)r;
    }
    return 1;
}

static int write_exact(int fd, const void *buf, size_t n) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < n) {
        ssize_t w = write(fd, p + sent, n - sent);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)w;
    }
    return 1;
}

static bool contains_bytes(const char *hay, size_t hay_len, const char *needle) {
    size_t nlen = strlen(needle);
    if (nlen == 0 || nlen > hay_len) return false;
    for (size_t i = 0; i + nlen <= hay_len; i++) {
        if (memcmp(hay + i, needle, nlen) == 0) return true;
    }
    return false;
}

static char *replace_all(
    const char *src,
    size_t src_len,
    const char *from,
    const char *to,
    size_t *out_len
) {
    size_t from_len = strlen(from);
    size_t to_len = strlen(to);
    if (from_len == 0) {
        *out_len = src_len;
        return NULL;
    }

    size_t count = 0;
    const char *p = src;
    const char *end = src + src_len;
    while (p + from_len <= end) {
        if (memcmp(p, from, from_len) == 0) {
            count++;
            p += from_len;
        } else {
            p++;
        }
    }
    if (count == 0) {
        *out_len = src_len;
        return NULL;
    }

    size_t new_len = src_len - count * from_len + count * to_len;
    char *dst = (char *)malloc(new_len + 1);
    if (!dst) {
        *out_len = src_len;
        return NULL;
    }

    char *q = dst;
    p = src;
    while (p < end) {
        if (p + from_len <= end && memcmp(p, from, from_len) == 0) {
            memcpy(q, to, to_len);
            q += to_len;
            p += from_len;
        } else {
            *q++ = *p++;
        }
    }
    dst[new_len] = '\0';
    *out_len = new_len;
    return dst;
}

/*
 * Provide safe compile-time fallbacks for SDK 27.x SwiftUI internal helper
 * macros that do not exist in Xcode 26.x's libSwiftUIMacros.dylib.
 */
static const char *try_synthetic_fallback(const char *req, size_t req_len) {
    if (!contains_bytes(req, req_len, "\"expandFreestandingMacro\"")) {
        return NULL;
    }
    if (!contains_bytes(req, req_len, "\"SwiftUIMacros\"")) {
        return NULL;
    }
    if (contains_bytes(req, req_len, "\"EntryTypeCheckMacro\"") ||
        contains_bytes(req, req_len, "\"EntryTypeCheckClassMacro\"")) {
        return "{\"expandFreestandingMacroResult\":{\"diagnostics\":[],\"expandedSource\":\"()\"}}";
    }
    return NULL;
}

int main(void) {
    for (;;) {
        uint64_t len = 0;
        int rc = read_exact(STDIN_FILENO, &len, sizeof(len));
        if (rc <= 0) break;
        if (len > (256ULL * 1024ULL * 1024ULL)) return 1;

        uint8_t *in_buf = (uint8_t *)malloc((size_t)len + 1);
        if (!in_buf) return 1;
        if (read_exact(STDIN_FILENO, in_buf, (size_t)len) <= 0) {
            free(in_buf);
            break;
        }
        in_buf[len] = '\0';

        const char *synthetic = try_synthetic_fallback((const char *)in_buf, (size_t)len);
        if (synthetic != NULL) {
            size_t slen = strlen(synthetic);
            uint64_t wire_len = (uint64_t)slen;
            int w1 = write_exact(STDOUT_FILENO, &wire_len, sizeof(wire_len));
            int w2 = write_exact(STDOUT_FILENO, synthetic, slen);
            free(in_buf);
            if (w1 <= 0 || w2 <= 0) break;
            continue;
        }

        uint8_t *out_buf = NULL;
        intptr_t out_len = 0;
        bool had_err = swift_inproc_plugins_handle_message(
            in_buf,
            (intptr_t)len,
            &out_buf,
            &out_len
        );
        free(in_buf);
        if (had_err || !out_buf || out_len < 0) {
            free(out_buf);
            return 1;
        }

        /*
         * Xcode 26.x's StateMacro prototype may emit SwiftUICore.State._makeStorage_v0,
         * which was finalized as SwiftUICore.State._makeStorage in SDK 27.x.
         */
        size_t final_len = (size_t)out_len;
        char *rewritten = replace_all(
            (const char *)out_buf,
            (size_t)out_len,
            "_makeStorage_v0",
            "_makeStorage",
            &final_len
        );
        const void *send_buf = rewritten ? (const void *)rewritten : (const void *)out_buf;
        uint64_t wire_len = (uint64_t)final_len;

        int w1 = write_exact(STDOUT_FILENO, &wire_len, sizeof(wire_len));
        int w2 = write_exact(STDOUT_FILENO, send_buf, final_len);
        free(rewritten);
        free(out_buf);
        if (w1 <= 0 || w2 <= 0) break;
    }
    return 0;
}
