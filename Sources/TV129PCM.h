// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// Signed stereo PCM from the ALAC decoder, up to 20 ms per callback.
static inline bool tv129Valid(size_t bytes) {
    return bytes && !(bytes % 4) && bytes <= 882 * 4;
}
static inline unsigned tv129Split(const int16_t *pcm, unsigned frames, float *left, float *right) {
    unsigned peak=0;
    for (unsigned i=0;i<frames;++i) {
        int l=pcm[2*i], r=pcm[2*i+1];
        left[i]=l/32768.f; right[i]=r/32768.f;
        unsigned a=(unsigned)(l<0?-l:l), b=(unsigned)(r<0?-r:r);
        if (a>peak) peak=a;
        if (b>peak) peak=b;
    }
    return peak;
}
