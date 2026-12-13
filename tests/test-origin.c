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
    puts("PASS direct, remote, idle, rapid flip, ambiguous windows excluded");
    return 0;
}
