// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "TV139Motion.h"

// Single reader. At most one sample window. No key, image or location leaves
// the app. Previous contacts are used only to distinguish motion from repeats.
typedef struct {
    uint64_t down,move,fromDown,queued,write,pre,sendAt;
    uint16_t w,h;
} TV139Flight;
typedef struct {
    TV139Contact contact;
    TVMTFrame previous;
    uint64_t idle;
    TV139Flight flight;
    unsigned observed;
} TV139Reader;
static inline uint64_t tv139Us(double t) {
    return t>0 && t<1.8e13 ? (uint64_t)(t*1e6) : 0;
}
static inline bool tv139Sent(TV139Reader *r,const TVMTFrame *f,double queued,double first,
                             double tx,double end,double lastBody) {
    const uint64_t when=tv139Us(queued),start=tv139Us(tx),done=tv139Us(end);
    const uint64_t last=tv139Us(lastBody);
    if (f->mask && !r->contact.mask)
        r->idle=last && when>=last ? when-last : 0;
    if (f->cancel || (f->mask && (f->mask!=r->contact.mask ||
        f->width!=r->previous.width || f->height!=r->previous.height))) r->flight.move=0;
    bool moved=false;
    for(int i=0;i<TVMTCount;++i)
        moved |= tvmtPhase(&r->previous,f,i)==TVMTMove;
    TV139Motion ev={0};
    r->previous=*f;
    if (!f->mask) memset(&r->previous,0,sizeof(r->previous));
    if (!tv139Visit(&r->contact,f,moved,when,true,&ev) || r->idle<250000 ||
        start<when || done<start) return false;
    uint64_t at=tv139Us(first);
    if (at<ev.pressedAt || at>when) at=when;
    TV139Flight v={ev.down,ev.move,at-ev.pressedAt,start-at,done-start,
                   r->idle,start,ev.width,ev.height};
    r->flight=v;
    r->observed=0;
    return true;
}
// Some images can already be in flight when a gesture starts. Reserve
// four spare positions. The server, using its own capture time, selects 8.
static inline bool tv139Snapshot(TV139Reader *r,int w,int h,double header,TV139Flight *out) {
    const uint64_t at=tv139Us(header);
    const TV139Flight v=r->flight;
    if (!v.move || at<v.sendAt) return false;
    if (w!=v.w || h!=v.h || at-v.sendAt>1800000 || r->observed>=12) {
        r->flight.move=0;
        return false;
    }
    ++r->observed;
    *out=v;
    return true;
}
