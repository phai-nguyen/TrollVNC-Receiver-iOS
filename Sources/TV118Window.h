// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include "TV117Request.h"

typedef struct {
    double sendMs, toHeaderMs, serverMs, outsideMs;
} TV118Timing;

// A tagged response acknowledges one of the two most recent real requests.
// Request numbers wrap naturally. No clock synchronization between phones.
static inline bool tv118Measure(TV118Timing *t, uint32_t sent, uint32_t ack,
                                uint64_t start, uint64_t finish, uint64_t header,
                                uint32_t service) {
    if ((uint32_t)(sent - ack) > 1 || !start || finish < start || header < finish) return false;
    t->sendMs = (finish - start) / 1000.0;
    t->toHeaderMs = (header - start) / 1000.0;
    t->serverMs = service / 1000.0;
    // Includes both devices' socket buffers, thread scheduling and transport.
    t->outsideMs = service != UINT32_MAX && t->toHeaderMs > t->serverMs
        ? t->toHeaderMs - t->serverMs : 0;
    return true;
}

// Once a validated TVW2 header consumes the last request, start the
// next incremental before the body read. Even during cooldown this leaves
// exactly one request. Reserve the second slot until decode for recovery.
static inline bool tv119MayPrime(const TV117Request *s, unsigned remaining,
                                 uint32_t flags, uint32_t bytes) {
    return s->ready && remaining == 0 && !flags && bytes > 0 && bytes <= 48u * 1024u;
}

static inline unsigned tv118Refill(const TV117Request *s, unsigned outstanding, bool refresh) {
    if (outstanding > 1) return 0;
    // Recovery replaces a refill. There can be one older request on the wire.
    if (refresh) return 1;
    unsigned target = s->ready && !s->cooldown ? 2u : 1u;
    return target - outstanding;
}
