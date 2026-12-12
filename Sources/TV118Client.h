// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <rfb/rfbclient.h>
#include "TV118Window.h"

// Call after a complete, nonempty full-screen H.264 body. The library validates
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
