// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    uint64_t last;
    unsigned generation, pending;
    bool playing;
} TV128Queue;
enum { TV128Buffer, TV128Start, TV128Continue, TV128Reset };
static inline void tv128Clear(TV128Queue *q) {
    q->generation++;
    q->last=0;
    q->pending=0;
    q->playing=false;
}
static inline void tv128Consumed(TV128Queue *q,unsigned generation) {
    if (q->generation==generation && q->pending) q->pending--;
}
static inline int tv128Enqueue(TV128Queue *q,uint64_t now) {
    bool reset=q->pending>=6 || (q->last && now-q->last>200000);
    if (reset) tv128Clear(q);
    q->last=now;
    q->pending++;
    if (reset) return TV128Reset;
    if (q->playing) return TV128Continue;
    if (q->pending<2) return TV128Buffer;
    q->playing=true;
    return TV128Start;
}
