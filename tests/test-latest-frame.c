// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV116LatestFrame.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    TV116LatestFrame slot = {0};
    int pixels[10000];
    TV116Frame frame = {&pixels[0], 628, 1116, true, 0, {0}};
    assert(!tv116Offer(&slot, frame));
    uint64_t first = slot.ticket;
    frame.reset = false;
    for (int i = 1; i < 10000; i++) {
        frame.pixel = &pixels[i];
        frame.readyAt = i;
        frame.trace.frame = (uint64_t)i;
        frame.trace.seq = (uint32_t)i + 9;
        frame.trace.decodeMs = i * 0.5;
        assert(tv116Offer(&slot, frame) == &pixels[i - 1]);
        assert(slot.ticket == first);
    }
    TV116Frame latest = tv116Take(&slot, first);
    assert(latest.pixel == &pixels[9999] && latest.reset && latest.readyAt == 9999);
    assert(latest.trace.frame==9999 && latest.trace.seq==10008 && latest.trace.decodeMs==4999.5);
    assert(!tv116Take(&slot, first).pixel);
    TV126Trace t = {.frame=3,.seq=42};
    assert(!tv126Sample(t,119.9,15.9,true));
    assert(tv126Sample(t,120,0,true) && tv126Sample(t,0,16,true));
    assert(tv126Sample(t,0,0,false));
    t.receiveGapMs=120;
    assert(tv126Sample(t,0,0,true));
    t.receiveGapMs=0;
    t.decodeMs=16;
    assert(tv126Sample(t,0,0,true));
    t.decodeMs=0;
    t.seq=120;
    assert(tv126Sample(t,0,0,true));
    t.seq=0; t.frame=120;
    assert(tv126Sample(t,0,0,true));
    puts("PASS: receive / decode / UI gaps and retained sequence across replacements");
    // A frame arriving during presentation gets its own callback.
    assert(!tv116Offer(&slot, frame));
    assert(slot.ticket != first && !tv116Take(&slot, first).pixel);
    uint64_t stale = slot.ticket;
    assert(tv116Clear(&slot) == frame.pixel);
    assert(!tv116Clear(&slot));
    assert(!tv116Offer(&slot, frame));
    assert(!tv116Take(&slot, stale).pixel);
    assert(!tv116Take(&slot, slot.ticket).reset);
    assert(!tv116Offer(&slot, frame));
    frame.width = 1116;
    frame.height = 628;
    frame.pixel = &pixels[1];
    assert(tv116Offer(&slot, frame) == &pixels[9999]);
    latest = tv116Take(&slot, slot.ticket);
    assert(latest.reset && latest.width == 1116 && latest.height == 628);
    assert(!tv116Clear(&slot));
    puts("PASS: latest of 10000, reset, single callback, invalidation, rotation");
    return 0;
}
