// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "TVMT1.h"
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

// Producers and the single RFB reader hold the same session lock only for
// queue operations. Do not hold it while writing to the network.
enum { TV121Capacity = 256 };
typedef enum { TV121Down, TV121Move, TV121Up, TV121Key, TV122Mark } TV121Kind;
typedef struct {
    double at;
    int x, y;
    uint32_t key;
    TV121Kind kind;
    bool pressed;
    bool motion;
    TVMTFrame contacts;
    double firstMotionAt;
} TV121Event;
typedef struct {
    TV121Event events[TV121Capacity];
    unsigned count, merged, overflows;
    bool pressed;
    uint8_t touchMask;
    TVMTFrame origin139;
    double first139;
} TV121Input;

// Merge movement only within a stable set of fingers. A partial lift must
// stay in the queue even if a remaining finger moves before the write.
static inline void tvmtEnqueue(TV121Input *q, TVMTFrame f, double at) {
    TV121Kind kind=!f.mask ? TV121Up : (f.mask & ~q->touchMask) ? TV121Down : TV121Move;
    bool motion=f.mask && f.mask==q->touchMask;
    if (motion && q->count) {
        TV121Event *last=&q->events[q->count-1];
        if (last->motion && last->contacts.mask==f.mask &&
            last->contacts.width==f.width && last->contacts.height==f.height) {
            --q->count;
            ++q->merged;
        }
    }
    if (q->count>=TV121Capacity) {
        ++q->overflows;
        q->count=0;
        TVMTFrame cancel=f; cancel.mask=0; cancel.cancel=true;
        q->events[q->count++]=(TV121Event){.at=at,.kind=TV121Up,.contacts=cancel};
        kind=f.mask?TV121Down:TV121Up;
        motion=false;
    }
    // Preserve the first changed coordinate's queue timestamp across merging.
    if (!motion || f.cancel) {
        q->first139=0;
        q->origin139=f;
        if (!f.mask) memset(&q->origin139,0,sizeof(q->origin139));
    } else if (!q->first139) {
        for (int i=0;i<TVMTCount;++i)
            if (tvmtPhase(&q->origin139,&f,i)==TVMTMove) q->first139=at;
    }
    q->events[q->count++]=(TV121Event){.at=at,.kind=kind,.pressed=f.mask!=0,
        .motion=motion,.contacts=f,.firstMotionAt=q->first139};
    q->pressed=f.mask!=0;
    q->touchMask=f.mask;
}

static inline void tv121Pointer(TV121Input *q, int x, int y, int mask, double at) {
    const bool pressed = mask == 1;
    TV121Kind kind = !pressed ? TV121Up : q->pressed ? TV121Move : TV121Down;
    if (kind == TV121Move && q->count && q->events[q->count - 1].kind == TV121Move) {
        --q->count;
        ++q->merged;
    }
    if (q->count >= TV121Capacity) {
        ++q->overflows;
        q->count = 0;
        q->events[q->count++] = (TV121Event){.kind=TV121Up,.at=at,.x=x,.y=y};
        kind = pressed ? TV121Down : TV121Up;
    }
    q->events[q->count++] = (TV121Event){.kind=kind,.at=at,.x=x,.y=y,.pressed=pressed};
    q->pressed = pressed;
}
// A marker shares the input queue only for ordering. It can never become a
// pointer or key event, break an active gesture, or evict an input event.
static inline bool tv122EndsDirect(TV121Event e) {
    return e.pressed && (e.kind == TV121Down || e.kind == TV121Move || e.kind == TV121Key);
}
static inline bool tv122Mark(TV121Input *q, bool direct, double at) {
    if (q->pressed || q->count >= TV121Capacity-1) return false;
    q->events[q->count++] = (TV121Event){.kind=TV122Mark,.at=at,.pressed=direct};
    return true;
}
static inline void tv121Key(TV121Input *q, uint32_t key, bool pressed, double at) {
    if (q->count < TV121Capacity)
        q->events[q->count++] = (TV121Event){.kind=TV121Key,.at=at,.key=key,.pressed=pressed};
}
static inline unsigned tv121Take(TV121Input *q, TV121Event *out) {
    const unsigned count = q->count;
    memcpy(out,q->events,count*sizeof(*out));
    q->count = 0; // pressed spans batches
    return count;
}

// One nonblocking local signal per empty-to-nonempty transition. If the pipe
// cannot be created, keep using the existing single reader without interrupts.
static inline void tv121Close(int fds[2]) {
    for (unsigned i=0; i<2; ++i) {
        if (fds[i] >= 0) close(fds[i]);
        fds[i] = -1;
    }
}
static inline bool tv121Open(int fds[2]) {
    if (pipe(fds) != 0) {
        fds[0] = fds[1] = -1;
        return false;
    }
    for (unsigned i=0; i<2; ++i) {
        int flags = fcntl(fds[i],F_GETFL);
        if (flags < 0 || fcntl(fds[i],F_SETFL,flags|O_NONBLOCK) < 0 ||
            fcntl(fds[i],F_SETFD,FD_CLOEXEC) < 0) {
            tv121Close(fds);
            return false;
        }
    }
    return true;
}
static inline void tv121Notify(const int fds[2]) {
    if (fds[1] < 0) return;
    while (write(fds[1],"i",1) < 0 && errno == EINTR) {}
}
static inline void tv121Drain(const int fds[2]) {
    if (fds[0] < 0) return;
    char buf[32];
    ssize_t n;
    do {
        n = read(fds[0],buf,sizeof(buf));
    } while (n == (ssize_t)sizeof(buf) || (n < 0 && errno == EINTR));
}
