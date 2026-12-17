#include "../Sources/TV129PCM.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    assert(!tv129Valid(0) && !tv129Valid(3) && !tv129Valid(3532));
    assert(tv129Valid(4) && tv129Valid(3528));
    float l[2],r[2];
    int16_t pcm[]={-32768,32767,0,-16384};
    assert(tv129Split(pcm,2,l,r)==32768 && l[0]==-1 && r[0]>.999f);
    assert(l[1]==0 && r[1]==-.5f);
    int16_t zero[2]={0};
    assert(!tv129Split(zero,1,l,r));
    puts("PASS stereo PCM, bounds, full scale and silence");
}
