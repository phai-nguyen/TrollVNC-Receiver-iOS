// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV116LatestFrame.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    TV116LatestFrame slot = {0};
    int pixels[10000];
    TV116Frame frame = {&pixels[0], 628, 1116, true, 0};
    assert(!tv116Offer(&slot, frame));
    uint64_t first = slot.ticket;
    frame.reset = false;
    for (int i = 1; i < 10000; i++) {
        frame.pixel = &pixels[i];
        frame.readyAt = i;
        assert(tv116Offer(&slot, frame) == &pixels[i - 1]);
        assert(slot.ticket == first);
    }
    TV116Frame latest = tv116Take(&slot, first);
    assert(latest.pixel == &pixels[9999] && latest.reset && latest.readyAt == 9999);
    assert(!tv116Take(&slot, first).pixel);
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
