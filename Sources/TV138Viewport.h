// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdbool.h>
#include "TV131Canvas.h"

typedef enum { TV138Free, TV138Portrait, TV138Landscape } TV138Axis;
typedef struct {
    double width, height, right, bottom;
    int turn;  // clockwise quarter turns in UIKit coordinates
} TV138Layout;

static inline TV138Axis tv138Axis(bool full, int w, int h) {
    if (!full || w<=0 || h<=0 || w==h) return TV138Free;
    return w>h ? TV138Landscape : TV138Portrait;
}

// When UIKit cannot turn the window (or has not done so yet), rotate the
// entire interactive stage. Translate the safe edges into stage coordinates.
static inline TV138Layout tv138Layout(TV138Axis axis, double w, double h,
    double top, double bottom, double left, double right, bool landscapeLeft) {
    if (w>0 && h>0) {
        if (axis==TV138Landscape && w<h)
            return (TV138Layout){h,w,bottom,left,1};
        if (axis==TV138Portrait && w>h)
            return landscapeLeft ? (TV138Layout){h,w,bottom,left,1}
                                 : (TV138Layout){h,w,top,right,-1};
    }
    return (TV138Layout){w,h,right,bottom,0};
}
