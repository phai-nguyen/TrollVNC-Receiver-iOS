// SPDX-License-Identifier: GPL-2.0-or-later
#include "../Sources/TV121Input.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    TV121Input q={0};
    TV121Event events[TV121Capacity];
    assert(tv122Mark(&q,true,0.25));
    tv121Pointer(&q,0,0,1,0.4);
    tv121Pointer(&q,1,2,1,0.5);
    tv121Pointer(&q,2,3,1,0.6);
    assert(!tv122Mark(&q,true,0.65));
    tv121Pointer(&q,2,3,0,0.7);
    assert(tv121Take(&q,events)==4);
    assert(events[0].kind==TV122Mark && events[0].pressed && events[0].at==0.25);
    assert(events[1].kind==TV121Down && events[2].kind==TV121Move && events[2].x==2);
    assert(events[3].kind==TV121Up && !q.pressed);
    assert(!tv122EndsDirect(events[0]) && tv122EndsDirect(events[1]));
    assert(tv122EndsDirect(events[2]) && !tv122EndsDirect(events[3]));
    assert(tv122EndsDirect((TV121Event){.kind=TV121Key,.pressed=true}));
    assert(tv122Mark(&q,true,1));
    assert(tv122Mark(&q,false,2));
    assert(tv121Take(&q,events)==2 && !events[1].pressed);
    for(unsigned i=0;i<TV121Capacity;i++) tv121Key(&q,i,true,1);
    assert(!tv122Mark(&q,true,3));
    assert(tv121Take(&q,events)==TV121Capacity);
    puts("PASS marker order, move coalescing, held gesture and full queue");
    return 0;
}
