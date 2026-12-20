// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdatomic.h>
#include <stdint.h>

// 0 is disarmed. The high bit marks a pending measurement for one release.
// The render callback samples both tokens BEFORE reading the ring. A late
// callback from before FLUSH cannot publish a measurement for a new stream.
#define TV132_PENDING (UINT64_C(1)<<63)
typedef struct {
    _Atomic(uint64_t) pull, signal;
} TV132Probe;
typedef struct {
    uint64_t pull, signal;
} TV132Tokens;

static inline void tv132Init(TV132Probe *p) {
    atomic_init(&p->pull,0);
    atomic_init(&p->signal,0);
}
static inline void tv132Arm(TV132Probe *p, uint64_t releaseUs) {
    uint64_t token=releaseUs ? TV132_PENDING|releaseUs : 0;
    atomic_store(&p->pull,token);
    atomic_store(&p->signal,token);
}
static inline TV132Tokens tv132Read(TV132Probe *p) {
    return (TV132Tokens){atomic_load(&p->pull),atomic_load(&p->signal)};
}
static inline void tv132Observe(TV132Probe *p, TV132Tokens t,
                                const float *l,const float *r,unsigned n,uint64_t us) {
    if (!n) return;
    if (t.pull & TV132_PENDING)
        atomic_compare_exchange_strong(&p->pull,&t.pull,us);
    if (t.signal & TV132_PENDING) {
        for (unsigned i=0;i<n;i++) {
            if (l[i]!=0 || r[i]!=0) {
                atomic_compare_exchange_strong(&p->signal,&t.signal,us);
                break;
            }
        }
    }
}
static inline double tv132Since(uint64_t us,uint64_t start) {
    return (!start || (us&TV132_PENDING) || us<start) ? -1.0 : (us-start)/1000.;
}
