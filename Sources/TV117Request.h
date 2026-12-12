// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#include <stdint.h>

// The RFB reader owns this state. Allow only one request for the next
// incremental update. Never discard a compressed frame to catch up.
typedef struct {
    bool ready;
    unsigned cooldown;
    double lastRefresh;
} TV117Request;

static inline bool tv117MayAdvance(const TV117Request *s, bool enabled, bool single,
                                   bool sent, bool resizing, uint32_t flags, uint32_t bytes) {
    return enabled && s->ready && !s->cooldown && single && !sent && !resizing &&
           flags == 0 && bytes > 0 && bytes <= 48u * 1024u;
}

static inline void tv117ReadDone(TV117Request *s, int64_t elapsedMs) {
    if (elapsedMs > 33) s->cooldown = 4;
    else if (s->cooldown) --s->cooldown;
}

static inline bool tv117RefreshDue(TV117Request *s, double now) {
    if (s->ready || (s->lastRefresh > 0 && now - s->lastRefresh < 1.0)) return false;
    s->lastRefresh = now;
    return true;
}
