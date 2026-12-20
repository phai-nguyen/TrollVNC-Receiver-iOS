// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>

typedef struct { double x,y,width,height; } TV131Rect;

// Video and pointer conversion share one centered, uncropped coordinate space.
static inline TV131Rect tv131Fit(double w,double h,int pixelsW,int pixelsH) {
    if (w<=0 || h<=0 || pixelsW<=0 || pixelsH<=0) return (TV131Rect){0};
    double iw=w,ih=h;
    if (w*pixelsH > h*pixelsW) iw=h*pixelsW/pixelsH;
    else ih=w*pixelsH/pixelsW;
    return (TV131Rect){(w-iw)*.5,(h-ih)*.5,iw,ih};
}
static inline uint16_t tv131Pixel(double p,double start,double span,int count) {
    if (count<=1 || span<=0 || p<=start) return 0;
    double value=(p-start)*count/span;
    return (uint16_t)(value>=count-1 ? count-1 : value);
}
