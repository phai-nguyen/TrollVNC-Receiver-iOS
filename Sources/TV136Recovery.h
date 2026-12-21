// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stdatomic.h>

// Only game150 publishes observations, once per decoder diagnostic. Packing
// a sequence with the estimate lets the mixer reject repeated stale values
// without consulting a clock. All times are in 44.1 kHz stereo frames.
enum { TV136Quiet=2*44100, TV136Expiry=26460, TV136Reserve=1764 };
typedef struct {
    _Atomic(uint64_t) snapshot, saved;
    atomic_uint speed, starts;
    uint32_t serial; // producer only
    uint64_t seen;   // remaining fields are mixer only
    unsigned age, quiet, high, severe, fraction;
} TV136Recovery;

static inline void tv136Reset(TV136Recovery *c) {
    c->seen=0;
    c->quiet=c->high=c->severe=c->fraction=0;
    c->age=TV136Expiry;
    atomic_store_explicit(&c->speed,0,memory_order_relaxed);
}
static inline void tv136Init(TV136Recovery *c) {
    c->serial=0;
    atomic_init(&c->snapshot,0);
    atomic_init(&c->speed,0);
    atomic_init(&c->saved,0);
    atomic_init(&c->starts,0);
    tv136Reset(c);
}

// Caller guarantees n <= available <= the ring capacity. Return the extra
// input frames to consume for this output block. Never change output length.
static inline unsigned tv136Extra(TV136Recovery *c,unsigned n,unsigned available,bool pressure) {
    uint64_t sample=atomic_load_explicit(&c->snapshot,memory_order_acquire);
    if(pressure || !sample || available<n+TV136Reserve) {
        tv136Reset(c);
        c->seen=sample;
        return 0;
    }
    if(c->quiet<TV136Quiet) c->quiet+=n;
    unsigned speed=atomic_load_explicit(&c->speed,memory_order_relaxed);
    if(c->seen!=sample) {
        c->seen=sample;
        c->age=0;
        unsigned total=(uint32_t)sample;
        if(total>=185) {
            if(c->high<2) ++c->high;
        } else c->high=0;
        if(total>=300) {
            if(c->severe<2) ++c->severe;
        } else c->severe=0;
        unsigned next=0;
        if(c->quiet>=TV136Quiet && (speed || c->high>=2) && total>155)
            next=total>=215 ? 2 : 1;
        // Only sustained excess can enter the faster tier. Leave it
        // promptly on a falling queue or too little decoded headroom.
        if(next==2 && (c->severe>=2 || (speed==3 && total>=270)))
            next=3;
        if(!speed && next) atomic_fetch_add_explicit(&c->starts,1,memory_order_relaxed);
        if(!next) c->fraction=0;
        speed=next;
        atomic_store_explicit(&c->speed,speed,memory_order_relaxed);
    } else if((c->age+=n)>=TV136Expiry) {
        tv136Reset(c);
        c->seen=sample;
        return 0;
    }
    if(speed==3 && available<n+(3*n+99)/100+2646) { // reserve 60 ms
        speed=2;
        atomic_store_explicit(&c->speed,speed,memory_order_relaxed);
    }
    unsigned hundredths=c->fraction+n*speed;
    unsigned extra=hundredths/100;
    if(n+extra+TV136Reserve>available) {
        tv136Reset(c);
        c->seen=sample;
        return 0;
    }
    c->fraction=hundredths%100;
    return extra;
}

// Interpolate both channels at the same position, including across ring
// wrap. Start and end each block at integer boundaries. The final sample
// uses only the consumed region since used > n implies floor((n-1)*used/n) <= used-2.
static inline void tv136Stereo(float *l,float *r,const float *left,const float *right,
                               unsigned cap,unsigned pos,unsigned n,unsigned used) {
    for(unsigned j=0;j<n;++j) {
        unsigned phase=j*used;
        unsigned a=(pos+phase/n)%cap,b=(a+1)%cap;
        float f=(float)(phase%n)/n;
        l[j]=left[a]+(left[b]-left[a])*f;
        r[j]=right[a]+(right[b]-right[a])*f;
    }
}
