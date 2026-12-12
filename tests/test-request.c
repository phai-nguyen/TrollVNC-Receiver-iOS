// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV117Request.h"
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
    puts("H.264 early request and decoder recovery PASS");
}
