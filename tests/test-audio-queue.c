// SPDX-License-Identifier: GPL-2.0-only
#include "../Sources/TV128Queue.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    TV128Queue q={0};
    assert(tv128Enqueue(&q,100)==TV128Buffer);
    assert(tv128Enqueue(&q,20100)==TV128Start);
    unsigned first=q.generation;
    for (int i=2;i<6;i++) assert(tv128Enqueue(&q,100+20000*i)==TV128Continue);
    assert(q.pending==6);
    assert(tv128Enqueue(&q,120100)==TV128Reset && q.pending==1);
    tv128Consumed(&q,first);
    assert(q.pending==1);
    assert(tv128Enqueue(&q,140100)==TV128Start);
    tv128Consumed(&q,q.generation);
    assert(q.pending==1);
    assert(tv128Enqueue(&q,400100)==TV128Reset && q.pending==1);
    assert(tv128Enqueue(&q,420100)==TV128Start);
    tv128Clear(&q);
    assert(!q.pending && !q.playing && !q.last);
    puts("PASS audio priming, bounded queue, late completion, gap recovery, disconnect");
}
