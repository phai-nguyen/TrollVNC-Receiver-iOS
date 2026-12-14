// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>

// All times are local monotonic microseconds. Do not subtract clocks
// across devices. Count complete-body intervals, including idle content.
typedef struct {
    uint32_t lastSeq, w, h;
    uint64_t first, last, sent[4], maxGap;
    uint64_t frames, shortGaps, longGaps, severeGaps;
} TV125Flow;

typedef struct {
    uint64_t gap;
    int64_t previous[4]; // age at header for seq-1, seq-2, seq-3, seq-4
} TV125Age;

static inline bool tv125Continuous(const TV125Flow *f, uint32_t seq, uint32_t w, uint32_t h) {
    return f->frames && w==f->w && h==f->h && seq==(uint32_t)(f->lastSeq+1u);
}

static inline TV125Age tv125Observe(TV125Flow *f, uint32_t seq, uint32_t w, uint32_t h,
                                    uint64_t header, uint64_t body, uint64_t sent) {
    TV125Age a = {0,{-1,-1,-1,-1}};
    if (!tv125Continuous(f,seq,w,h) || body < f->last) {
        *f = (TV125Flow){.w=w,.h=h,.first=body};
    } else {
        for (unsigned i=0;i<4 && i<f->frames;++i)
            if (header >= f->sent[i]) a.previous[i] = (int64_t)(header-f->sent[i]);
        a.gap = body - f->last;
        if (a.gap > f->maxGap) f->maxGap = a.gap;
        if (a.gap >= 200000) ++f->longGaps;
        else if (a.gap >= 120000) ++f->shortGaps;
        if (a.gap >= 300000) ++f->severeGaps;
    }
    for (int i=3;i>0;--i) f->sent[i]=f->sent[i-1];
    f->sent[0]=sent;
    f->lastSeq=seq;
    f->last=body;
    ++f->frames;
    return a;
}
