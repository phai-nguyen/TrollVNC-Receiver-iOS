// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV118Window.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    TV117Request s = {0};
    assert(!tv117MayAdvance(&s, true, true, false, false, 0, 100));
    s.ready = true;
    assert(tv117MayAdvance(&s, true, true, false, false, 0, 49152));
    assert(!tv117MayAdvance(&s, true, true, false, false, 0, 49153));
    assert(!tv117MayAdvance(&s, true, true, false, false, 0, 0));
    assert(!tv117MayAdvance(&s, true, true, false, false, 1, 100));
    assert(!tv117MayAdvance(&s, true, true, false, false, 2, 100));
    assert(!tv117MayAdvance(&s, false, true, false, false, 0, 100));
    assert(!tv117MayAdvance(&s, true, false, false, false, 0, 100));
    assert(!tv117MayAdvance(&s, true, true, false, true, 0, 100));
    assert(!tv117MayAdvance(&s, true, true, true, false, 0, 100));
    tv117ReadDone(&s, 1025);
    for (int i = 0; i < 4; i++) {
        assert(!tv117MayAdvance(&s, true, true, false, false, 0, 100));
        tv117ReadDone(&s, 12);
    }
    assert(tv117MayAdvance(&s, true, true, false, false, 0, 100));
    assert(!tv117RefreshDue(&s, 10));
    s.ready = false;
    assert(tv117RefreshDue(&s, 10));
    assert(!tv117RefreshDue(&s, 10.99));
    assert(tv117RefreshDue(&s, 11));
    s.ready = true;
    assert(!tv117RefreshDue(&s, 15));
    TV118Timing t;
    assert(tv118Measure(&t, 9, 8, 1000, 1150, 151000, 10000));
    assert(t.toHeaderMs == 150 && t.serverMs == 10 && t.outsideMs == 140);
    assert(!tv118Measure(&t, 9, 7, 1000, 1100, 1200, 100));
    assert(!tv118Measure(&t, 9, 10, 1000, 1100, 1200, 100));
    assert(!tv118Measure(&t, 9, 9, 0, 1100, 1200, 100));
    assert(tv118Measure(&t, 0, UINT32_MAX, 1000, 1100, 1200, 500) && t.outsideMs == 0);
    assert(tv118Refill(&s, 0, false) == 2 && tv118Refill(&s, 1, false) == 1);
    assert(tv118Refill(&s, 2, false) == 0);
    assert(tv119MayPrime(&s, 0, 0, 49152));
    assert(!tv119MayPrime(&s, 1, 0, 400));
    assert(!tv119MayPrime(&s, 2, 0, 400));
    assert(!tv119MayPrime(&s, 0, 1, 1000));
    assert(!tv119MayPrime(&s, 0, 2, 1000));
    assert(!tv119MayPrime(&s, 0, 0, 0));
    assert(!tv119MayPrime(&s, 0, 0, 49153));
    tv117ReadDone(&s, 34);
    for (int i = 0; i < 4; ++i) {
        assert(tv119MayPrime(&s, 0, 0, 512)); // one request can overlap a slow read
        assert(!tv119MayPrime(&s, 1, 0, 512));
        assert(tv118Refill(&s, 1, false) == 0 && tv118Refill(&s, 0, false) == 1);
        tv117ReadDone(&s, 12);
    }
    assert(tv118Refill(&s, 1, false) == 1);
    s.ready = false;
    assert(tv118Refill(&s, 1, false) == 0);
    assert(!tv119MayPrime(&s, 0, 0, 512));
    assert(tv118Refill(&s, 1, true) == 1);
    assert(tv118Refill(&s, 0, true) == 1);
    puts("H.264 early request, TVW2 header prime, timing, bounded refill, decoder recovery PASS");
}
