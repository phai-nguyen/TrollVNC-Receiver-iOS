// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <rfb/rfbclient.h>

// The TVP1 prefix carries a stream sequence, never a TVW2 request ID.
// Do not acknowledge anything until the full header is authenticated by
// the negotiated connection, checked for geometry and accepted in order.
static inline bool tv124Accept(rfbClient *cl) {
    if (!cl->tv124Offered || !cl->tv124Tagged || !cl->tv118Tagged || !cl->tv122Tagged ||
        !cl->FinishedFrameBufferUpdate || cl->tv117NextSent || cl->tv118OwnNext ||
        cl->requestedResize || cl->updateRect.x || cl->updateRect.y ||
        cl->updateRect.w != cl->width || cl->updateRect.h != cl->height ||
        (cl->tv124Active && cl->tv118Ack != (uint32_t)(cl->tv124Last + 1u))) return false;
    cl->tv124Active = TRUE;
    cl->tv124Last = cl->tv118Ack;
    cl->tv118OwnNext = TRUE;
    return true;
}

// Only the reader writes feedback. A decoder refresh is piggybacked on the
// matching ACK, so an old-size picture cannot request a new-size refresh.
static inline bool tv124Acknowledge(rfbClient *cl, bool refresh, uint32_t holdUs) {
    if (!cl->tv118OwnNext || !cl->tv124Active || !cl->tv124Tagged || cl->requestedResize)
        return false;
    const uint32_t seq = cl->tv124Last;
    const uint8_t ack[12] = {215, 'P', '1', (uint8_t)refresh,
        (uint8_t)(seq >> 24), (uint8_t)(seq >> 16), (uint8_t)(seq >> 8), (uint8_t)seq,
        (uint8_t)(holdUs >> 24), (uint8_t)(holdUs >> 16), (uint8_t)(holdUs >> 8), (uint8_t)holdUs};
    cl->tv118OwnNext = FALSE;
    return WriteToRFBServer(cl, (const char *)ack, sizeof(ack)) != 0;
}
