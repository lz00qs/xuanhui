#include "pair-mode.h"

#include <assert.h>
#include <stdio.h>

int main(void)
{
    xh_pair_mode_t p = {0};
    assert(!pair_reserve(&p, 0));
    assert(!pair_begin(&p, 2999, 3600));
    assert(!pair_begin(&p, 3000, 2999));
    assert(!pair_begin(&p, 3000, 5001));
    assert(!pair_begin(&p, 3000, 10000));
    assert(pair_begin(&p, 3000, 3000));
    assert(p.deadline_us == 186000000 && p.state == XH_PAIR_OPEN && p.with_ap);
    assert(!pair_open(&p, 6000001, false) && p.with_ap);
    pair_answer(&p, 7000000, true);
    assert(!p.granted && p.state == XH_PAIR_OPEN);
    assert(!pair_begin(&p, 8000, 4000));
    assert(p.deadline_us == 186000000);
    pair_expire(&p, 185999999);
    assert(p.state == XH_PAIR_OPEN);
    assert(!pair_reserve(&p, 186000000));
    assert(p.state == XH_PAIR_IDLE && !p.with_ap);

    assert(pair_begin(&p, 187000, 5000));
    uint32_t first = pair_reserve(&p, 193000000);
    assert(first && p.with_ap && !pair_reserve(&p, 193000001));
    assert(pair_result(&p, 193000002, first) == 0);
    pair_answer(&p, 194000000, false);
    assert(!p.granted && !p.deadline_us && pair_result(&p, 194000001, first) < 0);

    assert(pair_begin(&p, 195000, 3500));
    uint32_t second = pair_reserve(&p, 199000000);
    assert(second && second != first);
    pair_answer(&p, 200000000, true);
    assert(p.state == XH_PAIR_IDLE && p.granted && !p.with_ap && p.deadline_us == 230000000);
    assert(pair_result(&p, 201000000, first) < 0);
    assert(!pair_begin(&p, 201000, 3500));
    assert(pair_result(&p, 229999999, second) == 1);
    assert(pair_result(&p, 230000000, second) < 0);
    assert(!p.granted && !p.deadline_us);

    assert(pair_begin(&p, 231000, 3000));
    uint32_t last = pair_reserve(&p, 413900000);
    pair_answer(&p, 413999998, true);
    assert(pair_result(&p, 413999999, last) == 1);
    assert(pair_result(&p, 414000000, last) < 0);
    p.generation = UINT32_MAX;
    assert(pair_begin(&p, 415000, 3000));
    assert(pair_reserve(&p, 420000000) != 0);
    pair_answer(&p, 598000000, true);
    assert(!p.granted && p.state == XH_PAIR_IDLE);
    assert(pair_open(&p, 600000123, false));
    assert(!pair_begin(&p, 601000, 3000) && !p.with_ap && p.deadline_us == 780000123);
    uint32_t remote = pair_reserve(&p, 605000000);
    assert(remote && !p.with_ap && pair_result(&p, 606000000, remote) == 0);
    pair_answer(&p, 607000000, true);
    assert(!pair_open(&p, 608000000, false) && !p.with_ap);
    assert(pair_result(&p, 636999999, remote) == 1 && pair_result(&p, 637000000, remote) < 0);
    assert(pair_begin(&p, 638000, 3000) && p.with_ap);
    puts("PASS physical and BLE-only pairing windows, single reservation, stale replies and deadlines");
}
