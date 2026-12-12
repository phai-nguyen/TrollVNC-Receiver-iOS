// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <rfb/rfbclient.h>
#include "TV118Window.h"

// Call after validating a nonempty full-screen H.264 header. The library checks
// that the only other rectangle is the negotiated TVW2 acknowledgement.
static inline bool tv118Accept(rfbClient *cl, TV118Timing *t) {
    if (!cl->tv118Offered || !cl->tv118Tagged || cl->tv117NextSent || cl->requestedResize ||
        !cl->FinishedFrameBufferUpdate || cl->updateRect.x || cl->updateRect.y ||
        cl->updateRect.w != cl->width || cl->updateRect.h != cl->height) return false;
    const unsigned slot = cl->tv118Ack & 1u;
    if (!tv118Measure(t, cl->tv118Sent, cl->tv118Ack, cl->tv118StartUs[slot],
                      cl->tv118FinishUs[slot], cl->tv118HeaderUs, cl->tv118ServiceUs)) return false;
    cl->tv118StartUs[slot] = 0; // do not credit a repeated acknowledgement
    cl->tv118OwnNext = TRUE;
    return true;
}

// The reader is the only writer of update requests. A failed body read ends
// the session. A successful read always calls tv118Complete after decoding.
typedef enum { TV119Failed = -1, TV119Skipped = 0, TV119Primed = 1 } TV119Prime;
static inline TV119Prime tv119Prime(rfbClient *cl, const TV117Request *policy,
                                    uint32_t flags, uint32_t size) {
    if (!cl->tv118OwnNext || cl->requestedResize ||
        !tv119MayPrime(policy, cl->tv118Sent - cl->tv118Ack, flags, size)) return TV119Skipped;
    const uint32_t before = cl->tv118Sent;
    if (!SendIncrementalFramebufferUpdateRequest(cl) ||
        cl->tv118Sent != (uint32_t)(before + 1u)) return TV119Failed;
    return TV119Primed;
}

static inline bool tv118Complete(rfbClient *cl, const TV117Request *policy, bool refresh) {
    if (!cl->tv118OwnNext || cl->requestedResize) return false;
    cl->tv118OwnNext = FALSE;
    unsigned remaining = cl->tv118Sent - cl->tv118Ack;
    if (remaining > 1) return false;
    unsigned count = tv118Refill(policy, remaining, refresh);
    for (unsigned i = 0; i < count; ++i) {
        const uint32_t before = cl->tv118Sent;
        rfbBool ok = refresh ? SendFramebufferUpdateRequest(cl, 0, 0, cl->width, cl->height, FALSE)
                            : SendIncrementalFramebufferUpdateRequest(cl);
        if (!ok || cl->tv118Sent != (uint32_t)(before + 1u)) return false;
    }
    return true;
}
