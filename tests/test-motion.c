// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV121Input.h"
#include "../Sources/TV139Flight.h"
#include "../Sources/TV139Quality.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    TV121Input q={0};
    TVMTFrame f={.width=2208,.height=1242,.mask=1};
    TV121Event list[TV121Capacity];
    tvmtEnqueue(&q,f,1.0);
    tvmtEnqueue(&q,f,1.1);
    f.x[0]=5; tvmtEnqueue(&q,f,1.125);
    f.x[0]=9; tvmtEnqueue(&q,f,1.25);
    assert(tv121Take(&q,list)==2 && q.merged==2 && list[1].firstMotionAt==1.125);
    TV139Reader r={0};
    assert(!tv139Sent(&r,&list[0].contacts,1,0,1.001,1.002,0.75));
    assert(tv139Sent(&r,&f,1.25,list[1].firstMotionAt,1.5,1.51,0.75));
    assert(r.flight.move==2 && r.flight.down==1 && r.flight.pre==250000 &&
           r.flight.fromDown==125000 && r.flight.queued==375000);
    TV139Flight v={0};
    assert(!tv139Snapshot(&r,2208,1242,1.49,&v));
    for (unsigned i=0;i<12;++i) assert(tv139Snapshot(&r,2208,1242,1.6+i*.01,&v));
    assert(!tv139Snapshot(&r,2208,1242,1.9,&v));
    f.mask=0; assert(!tv139Sent(&r,&f,2,0,2,2,.75));
    f.mask=1; assert(!tv139Sent(&r,&f,3,0,3,3,2));
    f.mask=0; assert(!tv139Sent(&r,&f,3.2,0,3.2,3.2,2)); // tap
    f.mask=1; assert(!tv139Sent(&r,&f,4,0,4,4,3));
    f.mask=3; assert(!tv139Sent(&r,&f,4.1,0,4.1,4.1,3));
    f.mask=1; f.y[0]=7; assert(!tv139Sent(&r,&f,4.2,0,4.2,4.2,3));
    f.cancel=true; f.mask=0; assert(!tv139Sent(&r,&f,5,0,5,5,3));
    f.cancel=false; f.mask=1; assert(!tv139Sent(&r,&f,6,0,6,6,4));
    f.y[0]=8; assert(tv139Sent(&r,&f,6.1,0,6.1,6.1,4));
    assert(!tv139Snapshot(&r,1244,2212,6.2,&v));
    assert(!tv139Snapshot(&r,2208,1242,6.3,&v));
    f.mask=0; assert(!tv139Sent(&r,&f,7,0,7,7,4));
    f.mask=1; assert(!tv139Sent(&r,&f,8,0,8,8,7.751));
    f.x[0]=90;assert(!tv139Sent(&r,&f,8.1,0,8.1,8.1,7.751));
    TV139Quality qc={0};
    unsigned char bad[256]={0,0,0,1,0x65};
    assert(tv139ReadQP(&qc,bad,sizeof(bad))==-1);
    unsigned seed=1;
    for (size_t i=0;i<50000;++i) {
        bad[4]=(uint8_t)(1+i%9);
        for(unsigned k=5;k<sizeof(bad);++k){
            seed=seed*1664525u+1013904223u; bad[k]=(uint8_t)(seed>>24);
        }
        int qp=tv139ReadQP(&qc,bad,i%sizeof(bad));
        assert(qp>=-1 && qp<=51);
    }
    puts("PASS Receiver V0.3.40 first move, merged moves, tap, multi, cancel, rotation, idle cutoff, bounded QP reader");
}
