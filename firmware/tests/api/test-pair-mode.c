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
    assert(p.deadline_us == 186000000 && p.state == XH_PAIR_OPEN);
    pair_answer(&p, 7000000, true);
    assert(!p.granted && p.state == XH_PAIR_OPEN);
    assert(!pair_begin(&p, 8000, 4000));
    assert(p.deadline_us == 186000000);
    pair_expire(&p, 185999999);
    assert(p.state == XH_PAIR_OPEN);
    assert(!pair_reserve(&p, 186000000));
    assert(p.state == XH_PAIR_IDLE);

    assert(pair_begin(&p, 187000, 5000));
    uint32_t first = pair_reserve(&p, 193000000);
    assert(first && !pair_reserve(&p, 193000001));
    assert(pair_result(&p, 193000002, first) == 0);
    pair_answer(&p, 194000000, false);
    assert(!p.granted && !p.deadline_us && pair_result(&p, 194000001, first) < 0);

    assert(pair_begin(&p, 195000, 3500));
    uint32_t second = pair_reserve(&p, 199000000);
    assert(second && second != first);
    pair_answer(&p, 200000000, true);
    assert(p.state == XH_PAIR_IDLE && p.granted && p.deadline_us == 230000000);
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
    puts("PASS physical pairing window, single reservation, rejection, stale replies and absolute deadlines");
}
