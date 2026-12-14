// SPDX-License-Identifier: GPL-2.0-or-later
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../Sources/TV122Source.h"
int main(void) {
    assert(tvSourceOf(0,0,false)==TVUnmarked);
    assert(tvSourceOf(0,0,true)==TVRemote);
    assert(tvSourceOf(0,3,false)==TVTransition);
    assert(tvSourceOf(0,3,true)==TVMixed);
    assert(tvSourceOf(3,3,false)==TVDirect);
    assert(tvSourceOf(3,3,true)==TVMixed);
    assert(tvSourceOf(3,2,false)==TVTransition);
    assert(tvSourceOf(3,2,true)==TVMixed);
    assert(tvSourceOf(0,2,true)==TVMixed);
    assert(tvSourceOf(2,2,true)==TVRemote);
    assert(tvSourceOf(2,2,false)==TVUnmarked);
    assert(tvSourceOf(3,5,false)==TVTransition);
    assert(!strcmp(tvSourceName(TVRemote),"A14_REMOTE"));
    assert(!strcmp(tvSourceName(TVDirect),"A11_DIRECT"));
    assert(!strcmp(tvSourceName(TVMixed),"MIXED"));
    assert(!strcmp(tvSourceName(TVUnmarked),"UNMARKED"));
    assert(tv122Next(0,true)==3 && tv122Next(3,true)==3);
    assert(tv122Next(3,false)==2 && tv122Next(2,false)==2);
    assert(tv122Next(2,true)==5 && tv122Next(0xfffffffeu,true)==3);
    uint8_t payload[8], expected[]={214,'S','1',1,0x12,0x34,0x56,0x78};
    assert(!tv122Pack(0,payload) && !tv122Pack(1,payload));
    assert(tv122Pack(0x2468acf1u,payload) && !memcmp(payload,expected,8));
    TV122Total totals[3]={0}, a={.seconds=2,.submitted=100,.gaps=100,.slowGaps=1,.maxVTMs=4};
    assert(!tv122Accumulate(totals,TVUnmarked,a));
    assert(!tv122Accumulate(totals,TVTransition,a));
    assert(!tv122Accumulate(totals,TVMixed,a));
    assert(tv122Accumulate(totals,TVDirect,a));
    a.seconds=3; a.maxVTMs=2;
    assert(tv122Accumulate(totals,TVDirect,a));
    assert(tv122Accumulate(totals,TVRemote,a));
    a.seconds=1;
    assert(!tv122Accumulate(totals,TVDirect,a));
    assert(totals[TVDirect].submitted/totals[TVDirect].seconds==40);
    assert(totals[TVDirect].slowGaps==2 && totals[TVDirect].maxVTMs==4);
    assert(totals[TVRemote].submitted==100 && totals[TVRemote].samples==1);
    TV123Reads reads={0};
    tv123Read(&reads,49152,200);
    tv123Read(&reads,49153,199);
    tv123Read(&reads,58590,679);
    tv123Read(&reads,23,100);
    tv123Read(&reads,250000,99);
    assert(reads.large==3 && reads.over100==4 && reads.over200==2 && reads.largeOver200==1);
    a.seconds=2.3;
    a.reads=reads;
    assert(tv122Accumulate(totals,TVDirect,a));
    const TV123Snapshot first=tv123Snapshot(totals,2156,3);
    assert(first.throughFrame==2156 && first.excluded==3 && first.direct.samples==3);
    assert(first.direct.reads.over200==2 && first.remote.reads.over200==0);
    assert(!tv122Accumulate(totals,TVMixed,a));
    assert(tv122Accumulate(totals,TVRemote,a));
    const TV123Snapshot next=tv123Snapshot(totals,2245,4);
    assert(next.remote.reads.over200==2 && first.remote.reads.over200==0);
    assert(next.direct.reads.largeOver200==1 && next.remote.reads.largeOver200==1);
    assert(next.direct.submitted==first.direct.submitted && next.remote.submitted==200);
    puts("PASS read thresholds, independent snapshots and excluded partial intervals");
    puts("PASS direct, remote, idle, rapid flip, ambiguous windows excluded");
    return 0;
}
