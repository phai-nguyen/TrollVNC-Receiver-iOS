// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV138Viewport.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static void check(TV138Axis axis, double w, double h, int turn,
                  double right, double bottom, int rw, int rh) {
    TV138Layout r = tv138Layout(axis, w, h, 47, 34, 12, 18, false);
    assert(r.turn == turn && r.right == right && r.bottom == bottom);
    assert(r.width == (turn ? h : w) && r.height == (turn ? w : h));
    TV131Rect fit = tv131Fit(r.width, r.height, rw, rh);
    assert(fit.x >= 0 && fit.y >= 0 && (fit.x == 0 || fit.y == 0));
    assert(fabs(fit.width * rh - fit.height * rw) < 1e-6);
    assert(tv131Pixel(r.width / 2, fit.x, fit.width, rw) == rw/2);
    assert(tv131Pixel(r.height / 2, fit.y, fit.height, rh) == rh/2);
    // Apply the stage's centered quarter turn, then convert the hit to local coordinates.
    for (int i=0; i<4; i++) {
        double x=(i&1 ? .5 : -.5)*(fit.width-.1);
        double y=(i&2 ? .5 : -.5)*(fit.height-.1);
        double px = w/2 + (turn ? -turn*y : x);
        double py = h/2 + (turn ? turn*x : y);
        assert(px>=0 && px<w && py>=0 && py<h);
        double u = r.width/2 + (turn ? turn*(py-h/2) : px-w/2);
        double v = r.height/2 + (turn ? -turn*(px-w/2) : py-h/2);
        assert(tv131Pixel(u,fit.x,fit.width,rw)==(i&1 ? rw-1 : 0));
        assert(tv131Pixel(v,fit.y,fit.height,rh)==(i&2 ? rh-1 : 0));
    }
}
static void checkExit(double w, double h, int rw, int rh, bool left) {
    TV138Layout stage = tv138Layout(tv138Axis(true,rw,rh), w,h,
        w<h ? 47 : 0, w<h ? 34 : 21, w<h ? 0 : 47, w<h ? 0 : 47, left);
    TV131Rect image = tv131Fit(stage.width,stage.height,rw,rh);
    TV131Rect exit = tv139Button(stage,true,rw,rh);
    assert(exit.width==44 && exit.height==44);
    assert(exit.x>=0 && exit.y>=0);
    assert(exit.x+exit.width<=stage.width && exit.y+exit.height<=stage.height);
    if (rw<rh) {
        assert(exit.x==stage.width-stage.right-52);
        assert(exit.y>=image.y+image.height+8);
        assert(exit.y+44<=stage.height-16);
    } else {
        assert(exit.y==stage.height-stage.bottom-52);
        assert(exit.x>=image.x+image.width+8);
        assert(exit.x+44<=stage.width-16);
    }
}
static void testButton(void) {
    const int sizes[][2]={{428,926},{390,844},{375,812},{414,896},{430,932}};
    for (unsigned i=0;i<sizeof(sizes)/sizeof(sizes[0]);i++) {
        for(int turn=0;turn<2;turn++) {
            double w=sizes[i][turn], h=sizes[i][1-turn];
            checkExit(w,h,1244,2212,false);
            checkExit(w,h,1242,2208,true);
            checkExit(w,h,2208,1242,false);
            checkExit(w,h,2212,1244,true);
        }
    }
    TV138Layout p=tv138Layout(TV138Portrait,428,926,47,34,0,0,false);
    TV131Rect normal=tv139Button(p,false,1244,2212);
    assert(normal.x==376 && normal.y==840);
    assert(tv139Button(p,true,1244,2212).y>normal.y);
    assert(tv139Button(p,true,0,0).y==normal.y);
    // On a 16:9 display without bars, preserve the prior safe-area anchor.
    TV138Layout exact=tv138Layout(TV138Landscape,736,414,0,0,0,0,false);
    TV131Rect b=tv139Button(exact,true,2208,1242);
    assert(b.x==684 && b.y==362);
    puts("PASS 44pt exit button, A11 aspect-fit margins, normal mode and fallback rotations");
}
int main(void) {
    testButton();
    assert(tv138Axis(false,2208,1242)==TV138Free);
    assert(tv138Axis(true,0,0)==TV138Free);
    assert(tv138Axis(true,100,100)==TV138Free);
    assert(tv138Axis(true,-10,100)==TV138Free);
    TV138Axis p=tv138Axis(true,1244,2212), l=tv138Axis(true,2208,1242);
    assert(p==TV138Portrait && l==TV138Landscape);
    check(p,428,926,0,18,34,1244,2212);
    check(l,428,926,1,34,12,2208,1242);
    check(l,926,428,0,18,34,2208,1242);
    check(p,926,428,-1,47,18,1244,2212);
    assert(tv138Layout(p,926,428,0,21,47,47,true).turn==1);
    assert(tv138Layout(TV138Free,428,796,0,0,0,0,false).turn==0);
    assert(tv138Layout(l,0,926,0,0,0,0,false).turn==0);
    puts("PASS fullscreen axis, rotated safe edges, uncropped video and touch corners");
}
