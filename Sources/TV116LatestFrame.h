// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef TV116_LATEST_FRAME_H
#define TV116_LATEST_FRAME_H
#include <stdbool.h>
#include <stdint.h>
#include "TV139Flight.h"

// Copy the measurements with the decoded image. A scheduled block may
// present a later image than the one which originally scheduled it.
typedef struct {
    uint64_t frame;
    uint32_t seq, bytes;
    double headerGapMs, bodyMs, receiveGapMs, completeAt;
    double prepareMs, decodeMs, postReadMs;
    TV139Flight flight;
    uint64_t headerUs139;
    int qp139;
} TV126Trace;

static inline bool tv126Sample(TV126Trace t,double submitGapMs,double pendingMs,bool submitted) {
    return !submitted || t.frame==1 || (t.seq ? t.seq : t.frame)%120==0 ||
        t.receiveGapMs>=120 || t.decodeMs>=16 || pendingMs>=16 || submitGapMs>=120;
}

// One retained, already decoded image. Only the caller knows its release
// function. All slot operations are serialized with the VNCSession lock.
typedef struct {
    void *pixel;
    int width, height;
    bool reset;
    double readyAt;
    TV126Trace trace;
} TV116Frame;

typedef struct {
    TV116Frame pending;
    uint64_t ticket;
} TV116LatestFrame;

// A non-null result transfers ownership of a superseded image to the caller.
// Only an empty -> occupied transition needs a new main-queue callback.
static inline void *tv116Offer(TV116LatestFrame *slot, TV116Frame next) {
    void *old = slot->pending.pixel;
    if (old) {
        next.reset = next.reset || slot->pending.reset ||
            next.width != slot->pending.width || next.height != slot->pending.height;
    } else {
        ++slot->ticket;
    }
    slot->pending = next;
    return old;
}

// An old callback must never consume the next image after resize or Raw.
static inline TV116Frame tv116Take(TV116LatestFrame *slot, uint64_t ticket) {
    if (ticket != slot->ticket) return (TV116Frame){0};
    TV116Frame result = slot->pending;
    slot->pending = (TV116Frame){0};
    return result;
}

static inline void *tv116Clear(TV116LatestFrame *slot) {
    void *old = slot->pending.pixel;
    slot->pending = (TV116Frame){0};
    ++slot->ticket;
    return old;
}
#endif
