// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV121Input.h"
#include "../Sources/TV131Canvas.h"
#include <assert.h>

static void testMulti(void) {
    TV121Input q={0};
    TVMTFrame f={.width=2208,.height=1242,.mask=1,.x={0,2207},.y={1241,0}};
    assert(tvmtSupports("Demo [TVMT1] [TVA2]") && !tvmtSupports("Demo [TVA2]") && !tvmtSupports(NULL));
    tvmtEnqueue(&q,f,1);
    f.mask=3; tvmtEnqueue(&q,f,2);
    uint8_t buf[TVMTSize];
    tvmtPack(&q.events[1].contacts,buf);
    const uint8_t expected[TVMTSize]={216,'M','1',3,8,160,4,218,0,0,4,217,8,159,0,0};
    assert(!memcmp(expected,buf,sizeof(buf)));
    for (int i=0;i<1000;i++) {f.y[1]=i; tvmtEnqueue(&q,f,3+i);}
    f.mask=2; tvmtEnqueue(&q,f,1004);
    f.mask=31; tvmtEnqueue(&q,f,1005);
    f.mask=0; f.cancel=true; tvmtEnqueue(&q,f,1006);
    assert(q.count==6 && q.merged==999 && !q.pressed);
    assert(q.events[2].contacts.y[1]==999 && q.events[3].contacts.mask==2);
    assert(q.events[4].contacts.mask==31 && q.events[5].contacts.cancel);
    f.cancel=false;
    for(int i=0;i<TV121Capacity;i++) {f.mask=1+(i&1); tvmtEnqueue(&q,f,1007+i);}
    assert(q.overflows && q.events[0].contacts.cancel && !q.events[0].contacts.mask && q.pressed);
    TV131Rect r=tv131Fit(926,428,2208,1242);
    assert(r.y==0 && r.height==428 && r.x>82 && r.x<83);
    assert(tv131Pixel(r.x,r.x,r.width,2208)==0);
    assert(tv131Pixel(463,r.x,r.width,2208)==1104);
    assert(tv131Pixel(926,r.x,r.width,2208)==2207);
    assert(tv131Pixel(-20,r.y,r.height,1242)==0);
    r=tv131Fit(428,926,1242,2208);
    assert(r.x==0 && r.width==428 && r.y>82 && r.y<83);
    assert(tv131Pixel(926,r.y,r.height,2208)==2207);
    assert(tv131Fit(12,0,10,10).width==0);
}
#ifndef TVMT_TEST_EMBEDDED
int main(void) { testMulti(); }
#endif
