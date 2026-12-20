// SPDX-License-Identifier: GPL-2.0-or-later
#define _POSIX_C_SOURCE 200809L
#include "../Sources/TV108RFBRead.h"
#include "../Sources/TV121Input.h"
#include "../Sources/TV125Flow.h"
#include <assert.h>
#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    int peer, local, signal[2];
    int calls;
    bool beforeTail, fail;
} Pair;

static void *peer(void *opaque) {
    Pair *p = opaque;
    assert(write(p->peer, "ab", 2) == 2);
    struct timespec d = {.tv_nsec = 12000000};
    nanosleep(&d, NULL);
    assert(write(p->signal[1], "!", 1) == 1);
    // Wait for input before delivering the final two bytes of the frame.
    struct pollfd fd = {.fd=p->peer, .events=POLLIN};
    p->beforeTail = poll(&fd, 1, 350) > 0;
    if (p->beforeTail) {
        char c;
        assert(read(p->peer, &c, 1) == 1 && c == 'P');
    }
    assert(write(p->peer, "cdX", 3) == 3);
    return NULL;
}

static bool flush(void *opaque, bool reading) {
    Pair *p = opaque;
    ++p->calls;
    tv121Drain(p->signal);
    if (p->fail) return false;
    return write(p->local, reading ? "P" : "I", 1) == 1;
}

static void queueTest(void) {
    TV121Input q = {0};
    TV121Event out[TV121Capacity];
    tv121Pointer(&q,10,22,1,1);
    tv121Pointer(&q,20,23,1,2);
    tv121Pointer(&q,30,24,1,3);
    tv121Pointer(&q,35,25,0,4);
    assert(tv121Take(&q,out)==3 && q.count==0 && q.merged==1);
    assert(out[0].kind==TV121Down && out[0].x==10 && out[0].at==1);
    assert(out[1].kind==TV121Move && out[1].x==30 && out[1].at==3);
    assert(out[2].kind==TV121Up && out[2].x==35);
    tv121Pointer(&q,8,6,1,1);
    assert(tv121Take(&q,out)==1 && out[0].kind==TV121Down);
    for(int i=0;i<20000;i++) tv121Pointer(&q,i,6,1,3);
    tv121Key(&q,42,true,3);
    tv121Pointer(&q,9,6,1,4);
    tv121Key(&q,42,false,4);
    tv121Pointer(&q,10,6,0,5);
    assert(tv121Take(&q,out)==5 && out[0].kind==TV121Move && out[0].x==19999);
    assert(out[1].kind==TV121Key && out[1].key==42 && out[1].pressed);
    assert(out[2].kind==TV121Move && out[3].kind==TV121Key && !out[3].pressed);
    assert(out[4].kind==TV121Up && !q.pressed);
    for(int i=0;i<120;i++){
        tv121Pointer(&q,i,0,1,6); tv121Pointer(&q,i,0,0,7);
    }
    assert(tv121Take(&q,out)==240);
    for(int i=0;i<240;i++) assert(out[i].kind==(i%2?TV121Up:TV121Down));
    for(int i=0;i<512;i++) tv121Pointer(&q,i,0,1-i%2,9);
    assert(q.overflows && q.count<=TV121Capacity);
    assert(q.events[0].kind==TV121Up && q.events[q.count-1].kind==TV121Up);
    puts("PASS touch edges, 20000 moves, key boundaries, rapid taps and bounded overflow");
}

static void checkFlow(void) {
    TV125Flow f={0};
    uint64_t body=1000000;
    uint32_t seq=UINT32_MAX-2u;
    TV125Age a=tv125Observe(&f,seq,1112,626,body-3000,body,body+5000);
    assert(!a.gap && a.previous[0]==-1);
    const unsigned gaps[]={119999,120000,199999,200000,299999,300000,644000};
    for (unsigned i=0;i<sizeof(gaps)/sizeof(gaps[0]);++i) {
        body+=gaps[i];
        a=tv125Observe(&f,++seq,1112,626,body-3000,body,body+5000);
        assert(a.gap==gaps[i] && a.previous[0]==(int64_t)gaps[i]-8000);
    }
    assert(a.previous[3]==644000+300000+299999+200000-8000);
    assert(f.frames==8 && f.maxGap==644000 && f.shortGaps==2 && f.longGaps==4 && f.severeGaps==2);
    a=tv125Observe(&f,++seq,628,1116,body,body+1000000,body+1004000);
    assert(f.frames==1 && !a.gap && !f.shortGaps && !f.longGaps && a.previous[0]==-1);
    a=tv125Observe(&f,seq+2,628,1116,body+2000000,body+2000010,body+2000012);
    assert(f.frames==1 && !f.maxGap && !a.gap && a.previous[0]==-1);
    puts("PASS TVP1 feedback history, 120/200/300 ms buckets, rotation, wrap, sequence reset");
}

#define TVMT_TEST_EMBEDDED
#include "test-multitouch.c"
int main(void) {
    testMulti();
    checkFlow();
    Pair p={0};
    int sockets[2];
    assert(socketpair(AF_UNIX,SOCK_STREAM,0,sockets)==0);
    p.peer=sockets[1]; p.local=sockets[0];
    char *begin="Z"; unsigned buffered=1; char out[8];
    atomic_bool cancelled=false;
    pthread_t worker;
    queueTest();
    assert(tv121Open(p.signal));
    const TV108Wake wake={p.signal[0],flush,&p};
    assert(!pthread_create(&worker,NULL,peer,&p));
    TV108ReadResult r = tv108ReadResponsive(p.local,&begin,&buffered,out,5,1500,2000,&cancelled,NULL,NULL,&wake);
    assert(!pthread_join(worker,NULL));
    assert(r.status==TV108ReadComplete && !buffered && !memcmp(out,"Zabcd",5));
    assert(read(p.local,out,1)==1 && out[0]=='X');
    fprintf(stderr,"dispatched input while final frame bytes were withheld: %s\n",p.beforeTail?"yes":"no");
    assert(p.beforeTail && p.calls==1);
    tv121Notify(p.signal);
    assert(tv108WaitReadable(p.local,100,&wake,false)==0 && p.calls==2);
    assert(read(p.peer,out,1)==1 && out[0]=='I');
    assert(tv108WaitReadable(p.local,2,&wake,false)==0 && p.calls==2);
    tv121Notify(p.signal);
    assert(write(p.peer,"d",1)==1);
    assert(tv108WaitReadable(p.local,100,&wake,false)==1 && p.calls==3);
    assert(read(p.local,out,1)==1 && out[0]=='d');
    assert(read(p.peer,out,1)==1 && out[0]=='I');
    p.fail=true;
    tv121Notify(p.signal);
    r=tv108ReadResponsive(p.local,&begin,&buffered,out,1,100,500,&cancelled,NULL,NULL,&wake);
    assert(r.status==TV108ReadSocketError && p.calls==4 && !r.bytes);
    p.fail=false;
    tv121Notify(p.signal);
    r=tv108ReadResponsive(p.local,&begin,&buffered,out,1,30,500,&cancelled,NULL,NULL,&wake);
    assert(r.status==TV108ReadInactivity && p.calls==5 && !r.bytes);
    tv121Notify(p.signal);
    atomic_store(&cancelled,true);
    r=tv108ReadResponsive(p.local,&begin,&buffered,out,1,100,500,&cancelled,NULL,NULL,&wake);
    assert(r.status==TV108ReadCancelled && p.calls==5);
    tv121Close(p.signal);
    assert(p.signal[0]==-1 && p.signal[1]==-1);
    puts("PASS wake during read, idle, simultaneous readiness, failure, timeout, stop");
    close(p.local); close(p.peer);
    return 0;
}
