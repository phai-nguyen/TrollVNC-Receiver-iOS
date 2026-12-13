// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "TV108RFBRead.h"
#include "TV118Client.h"

// Stack-owned on the reader thread for the duration of a single body read.
// No request is issued until the tagged header was validated by tv118Accept.
typedef struct {
    rfbClient *client;
    const TV117Request *policy;
    const atomic_bool *cancelled;
    uint32_t flags, size;
    TV119Prime prime;
    uint32_t left;
    int64_t atMs;
    uint64_t writeUs;
    bool watched;
    const TV108Wake *wake;
} TV120Tail;

static inline bool tv120Progress(void *context, const TV108ReadResult *r) {
    TV120Tail *t = context;
    if (t->prime != TV119Skipped || t->flags || t->size <= 48u * 1024u ||
        !r->bytes || r->bytes >= t->size || atomic_load(t->cancelled)) return true;
    const uint32_t left = t->size - (uint32_t)r->bytes;
    // At most 16 KiB remaining, no long pause and an estimated tail <= 24 ms.
    // Defer to the original post-decode refill when the stream is stalling.
    if (left > 16u * 1024u || r->maxPauseMs > 33 || r->lastMs > 180 ||
        (uint64_t)left * (uint64_t)r->lastMs > 24ull * r->bytes) return true;
    // Re-check ownership, resize, decode readiness and outstanding count
    // using the same guards as a header prime. Only the unread suffix is small.
    t->prime = tv119Prime(t->client, t->policy, t->flags, left);
    if (t->prime == TV119Primed) {
        t->left = left;
        t->atMs = r->lastMs;
        const unsigned slot = t->client->tv118Sent & 1u;
        const uint64_t begin = t->client->tv118StartUs[slot], end = t->client->tv118FinishUs[slot];
        if (begin && end >= begin) t->writeUs = end - begin;
    }
    return t->prime != TV119Failed;
}

static inline TV108ReadResult tv120ReadBody(TV120Tail *t, bool matched, void *out,
                                            int idleMs, int limitMs) {
    rfbClient *cl = t->client;
    t->watched = matched && cl->tv118OwnNext && !cl->requestedResize &&
        cl->tv118Sent == cl->tv118Ack && t->policy->ready &&
        !t->flags && t->size > 48u * 1024u;
    return tv108ReadResponsive(cl->sock, &cl->bufoutptr, &cl->buffered, out, t->size,
        idleMs, limitMs, t->cancelled, t->watched ? tv120Progress : NULL, t, t->wake);
}
