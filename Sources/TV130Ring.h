// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include "TV129PCM.h"
#include "TV136Recovery.h"
#include <stdatomic.h>
#include <string.h>

// One serial decoder producer, one AVAudioSourceNode consumer. All cursors
// count stereo frames. The producer never modifies the reader's cursor.
enum { TV130Capacity=16384, TV130Limit=8820, TV134GameLimit=4410, TV130Prime=1764 };
enum { TV135Levels=2, TV135StableFrames=10*44100 };
_Static_assert(TV134GameLimit+TV135Levels*TV130Prime<=TV130Capacity, "PCM capacity");
_Static_assert(TV134GameLimit-TV130Prime>=882, "allow a full write before re-prime");
typedef struct {
    _Atomic(uint64_t) head, tail, cutoff;
    _Atomic(uint64_t) rendered, underruns, missing, priming;
    unsigned limit;  // immutable after the producer publishes the ring
    bool adaptive;   // immutable, enabled only in game150
    TV136Recovery recovery;
    atomic_bool pressure;
    atomic_uint level, boosts; // only the consumer changes levels
    unsigned stable; // consumer only, counts successful playback frames
    uint64_t applied; // consumer only
    bool running;     // consumer only
    float left[TV130Capacity], right[TV130Capacity];
} TV130Ring;

static inline void tv134InitRing(TV130Ring *q, bool game) {
    q->limit=game?TV134GameLimit:TV130Limit;
    q->adaptive=false; q->stable=0;
    tv136Init(&q->recovery);
    atomic_init(&q->pressure,false);
    atomic_init(&q->level,0); atomic_init(&q->boosts,0);
    atomic_init(&q->head,0); atomic_init(&q->tail,0); atomic_init(&q->cutoff,0);
    atomic_init(&q->rendered,0); atomic_init(&q->underruns,0);
    atomic_init(&q->missing,0); atomic_init(&q->priming,0);
    q->applied=0; q->running=false;
}
static inline void tv130Init(TV130Ring *q) { tv134InitRing(q,false); }
static inline void tv135InitAdaptive(TV130Ring *q) {
    tv134InitRing(q,true);
    q->adaptive=true;
}
// Called with deltas from the decoder worker, typically once per 32 packets.
// Coalesce hints until the next render. A lone resend is not a burst.
static inline void tv135Network(TV130Ring *q,unsigned replies,unsigned late,unsigned lost) {
    if(q->adaptive && (lost || late>=2 || replies>=4))
        atomic_store_explicit(&q->pressure,true,memory_order_relaxed);
}
static inline unsigned tv135Limit(TV130Ring *q) {
    return q->limit + (q->adaptive?atomic_load_explicit(&q->level,memory_order_relaxed)*TV130Prime:0);
}
// Render thread only. Adjust decode-ahead immediately. A higher refill
// threshold is used only after a short read, never to pause good audio.
static inline bool tv135Adapt(TV130Ring *q,unsigned level,unsigned frames,bool starved) {
    bool burst=atomic_exchange_explicit(&q->pressure,false,memory_order_relaxed);
    if(starved || burst) {
        q->stable=0;
        if(level<TV135Levels) {
            atomic_store_explicit(&q->level,level+1,memory_order_relaxed);
            atomic_fetch_add_explicit(&q->boosts,1,memory_order_relaxed);
        }
    } else if(level && (q->stable+=frames)>=TV135StableFrames) {
        q->stable=0;
        atomic_store_explicit(&q->level,level-1,memory_order_relaxed);
    }
    return burst || starved;
}
static inline unsigned tv130Queued(TV130Ring *q) {
    uint64_t r=atomic_load_explicit(&q->tail,memory_order_acquire);
    uint64_t cut=atomic_load_explicit(&q->cutoff,memory_order_acquire);
    uint64_t w=atomic_load_explicit(&q->head,memory_order_acquire);
    return (unsigned)(w-(r>cut?r:cut));
}
// Serial decoder output queue only. Take the PCM reading when the ALAC
// report arrives, not when the UI periodically formats its log.
static inline void tv136Backlog(TV130Ring *q,unsigned alacMs) {
    if(!q->adaptive) return;
    TV136Recovery *c=&q->recovery;
    unsigned pcmMs=(tv130Queued(q)*10+220)/441;
    uint32_t total=(alacMs>4000?4000:alacMs)+pcmMs;
    uint64_t snapshot=((uint64_t)++c->serial<<32)|total;
    atomic_store_explicit(&c->snapshot,snapshot,memory_order_release);
}
// Publish the boundary. Storage isn't reused until the render thread releases it.
static inline void tv130Flush(TV130Ring *q) {
    if(q->adaptive) {
        atomic_store_explicit(&q->pressure,false,memory_order_relaxed);
        atomic_store_explicit(&q->recovery.snapshot,0,memory_order_release);
    }
    atomic_store_explicit(&q->cutoff,atomic_load_explicit(&q->head,memory_order_relaxed),memory_order_release);
}
static inline bool tv130Push(TV130Ring *q,const int16_t *pcm,unsigned n,unsigned *peak) {
    if(!n || n>882 || tv130Queued(q)+n>tv135Limit(q)) return false;
    uint64_t w=atomic_load_explicit(&q->head,memory_order_relaxed);
    if(w-atomic_load_explicit(&q->tail,memory_order_acquire)+n>TV130Capacity) return false;
    unsigned pos=(unsigned)(w%TV130Capacity);
    unsigned first=n<TV130Capacity-pos?n:TV130Capacity-pos;
    unsigned a=tv129Split(pcm,first,q->left+pos,q->right+pos);
    unsigned b=tv129Split(pcm+first*2,n-first,q->left,q->right);
    if(a>*peak) *peak=a;
    if(b>*peak) *peak=b;
    atomic_store_explicit(&q->head,w+n,memory_order_release);
    return true;
}
// Real-time thread: no locks, scheduling, allocations, logging or waiting.
static inline unsigned tv130Pull(TV130Ring *q,float *l,float *r,unsigned n) {
    uint64_t read=atomic_load_explicit(&q->tail,memory_order_relaxed);
    uint64_t head=atomic_load_explicit(&q->head,memory_order_acquire);
    uint64_t cut=atomic_load_explicit(&q->cutoff,memory_order_acquire);
    if(cut!=q->applied) {
        read=cut;
        q->applied=cut;
        q->running=false;
        if(q->adaptive) {
            atomic_store_explicit(&q->level,0,memory_order_relaxed);
            q->stable=0;
            tv136Reset(&q->recovery);
        }
        if(head<cut) head=cut;
    }
    unsigned available=(unsigned)(head-read);
    unsigned level=q->adaptive?atomic_load_explicit(&q->level,memory_order_relaxed):0;
    if(available>=TV130Prime*(1+level)) q->running=true;
    unsigned take=q->running?(available<n?available:n):0;
    unsigned extra=0;
    if(q->adaptive && q->running && n) {
        bool pressure=tv135Adapt(q,level,take,take<n);
        extra=tv136Extra(&q->recovery,take,available,pressure);
    }
    unsigned pos=(unsigned)(read%TV130Capacity);
    unsigned first=take<TV130Capacity-pos?take:TV130Capacity-pos;
    if(extra) {
        tv136Stereo(l,r,q->left,q->right,TV130Capacity,pos,take,take+extra);
        atomic_fetch_add_explicit(&q->recovery.saved,extra,memory_order_relaxed);
    } else if(take) {
        memcpy(l,q->left+pos,first*sizeof(float));
        memcpy(r,q->right+pos,first*sizeof(float));
        memcpy(l+first,q->left,(take-first)*sizeof(float));
        memcpy(r+first,q->right,(take-first)*sizeof(float));
    }
    if(take) atomic_fetch_add_explicit(&q->rendered,take,memory_order_relaxed);
    if(take<n) {
        memset(l+take,0,(n-take)*sizeof(float));
        memset(r+take,0,(n-take)*sizeof(float));
        if(q->running) {
            atomic_fetch_add_explicit(&q->underruns,1,memory_order_relaxed);
            atomic_fetch_add_explicit(&q->missing,n-take,memory_order_relaxed);
            q->running=false;
        } else atomic_fetch_add_explicit(&q->priming,n,memory_order_relaxed);
    }
    atomic_store_explicit(&q->tail,read+take+extra,memory_order_release);
    return take;
}
