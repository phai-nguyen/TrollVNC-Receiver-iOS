// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <rfb/rfbclient.h>
#include "TV122Source.h"

// Never send a nonstandard client message on the strength of an offer alone.
// Require a valid matching acknowledgement with the dedicated TVSR1 tag.
static inline bool tv122Confirm(rfbClient *cl, bool matched) {
    if (!matched || !cl->tv122Offered || !cl->tv122Tagged || cl->tv122Confirmed) return false;
    cl->tv122Confirmed = TRUE;
    return true;
}
static inline bool tv122SendMarker(rfbClient *cl, uint32_t token) {
    if (!cl->tv122Offered || !cl->tv122Confirmed) return true;
    uint8_t msg[8];
    return tv122Pack(token,msg) && WriteToRFBServer(cl,(const char *)msg,sizeof(msg));
}
