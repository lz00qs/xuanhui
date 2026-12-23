#include "wheel.h"

void wheel_cancel(wheel_t *s)
{
    s->report.active = 0;
    s->report.adjusting = false;
    s->report.blocked = true;
    s->initialized = false;
    s->raw = s->stable = 0;
}

static unsigned brightness(wheel_t *s, light_target_t *t, unsigned amount, int64_t now)
{
    int dir = s->report.active == WHEEL_RIGHT ? 1 : -1;
    int minimum = s->min_pct ? s->min_pct : 1;
    int maximum = s->max_pct ? s->max_pct : 100;
    int pct = t->brightness_pct + dir * (int)amount;
    if (pct < minimum) pct = minimum;
    if (pct > maximum) pct = maximum;
    unsigned steps = (pct - t->brightness_pct) * dir;
    if (!steps) {
        s->at_limit = true;
        light_change(t, LIGHT_POWER, 1);
        return 0;
    }
    light_adjust(t, LIGHT_BRIGHTNESS, pct);
    // Reach each integer target by the next repeat, including the first
    // five points. Shorten a partial step near either end of the range.
    t->brightness_until_ms = s->next_repeat_ms;
    if (now + steps * WHEEL_STEP_MS < t->brightness_until_ms)
        t->brightness_until_ms = now + steps * WHEEL_STEP_MS;
    s->at_limit = dir > 0 ? pct == maximum : pct == minimum;
    return steps;
}

static void temperature(wheel_t *s, light_target_t *t, int64_t now)
{
    wheel_report_t *r = &s->report;
    int64_t elapsed = now - s->pressed_ms - WHEEL_LONG_MS;
    if (elapsed < 0 || s->at_limit) return;
    if (!r->adjusting) {
        int dir = r->last_direction > 0 ? -1 : 1;
        if ((dir > 0 && t->cct_k == LIGHT_COOL_K) || (dir < 0 && t->cct_k == LIGHT_WARM_K))
            dir = -dir;
        r->last_direction = dir;
        r->adjusting = true;
        ++r->holds;
        s->applied_k = 0;
    }
    // Absolute time, fractional K retained. The first kelvin at 600 ms
    // distinguishes even a threshold-length hold from a short press.
    int64_t count = elapsed * WHEEL_K_PER_SEC / 1000;
    if (!count) count = 1;
    if (count <= s->applied_k) return;
    int64_t k = t->cct_k + r->last_direction * (count - s->applied_k);
    s->applied_k = count;
    if (k < LIGHT_WARM_K) k = LIGHT_WARM_K;
    if (k > LIGHT_COOL_K) k = LIGHT_COOL_K;
    light_adjust(t, LIGHT_CCT, k);
    s->at_limit = k == LIGHT_WARM_K || k == LIGHT_COOL_K;
}

static int64_t edge(const wheel_t *s, unsigned key)
{
    return s->edge_ms[key == WHEEL_LEFT ? 0 : key == WHEEL_MIDDLE ? 1 : 2];
}

static void update(wheel_t *s, light_target_t *t, unsigned keys, int64_t now)
{
    wheel_report_t *r = &s->report;
    if (!s->initialized || now < s->last_ms) {
        wheel_cancel(s);
        s->initialized = true;
        s->up_since = now;
    }
    s->last_ms = now;
    if (r->blocked) {
        // Require an observed all-up interval at boot, after an external
        // shutdown and after conflicts. A held key cannot become a new press.
        if (keys) s->up_since = -1;
        else if (s->up_since < 0) s->up_since = now;
        else if (now - s->up_since >= WHEEL_DEBOUNCE_MS) r->blocked = false;
        return;
    }
    unsigned pressed = 0;
    for (int i = 0; i < 3; ++i) {
        unsigned bit = 1U << i;
        if ((keys ^ s->raw) & bit) s->edge_ms[i] = now;
        if (((keys ^ s->stable) & bit) && now - s->edge_ms[i] >= WHEEL_DEBOUNCE_MS) {
            s->stable ^= bit;
            pressed |= keys & bit;
        }
    }
    s->raw = keys;
    if (!r->active && pressed) {
        if (pressed & (pressed - 1)) {
            ++r->conflicts;
            wheel_cancel(s);
            return;
        }
        r->active = pressed;
        s->at_limit = false;
        s->pressed_ms = edge(s, pressed);
        if (pressed != WHEEL_MIDDLE) {
            if (pressed == WHEEL_LEFT) ++r->left;
            else ++r->right;
            s->next_repeat_ms = s->pressed_ms + WHEEL_REPEAT_MS;
            brightness(s, t, WHEEL_TAP_PCT, now);
            r->adjusting = true;
        }
    }
    if (!r->active) return;
    if (!(keys & r->active)) {
        // The very first up sample freezes progression. Only classification
        // and ownership transfer wait for confirmation. No repeat catch-up.
        int64_t up = edge(s, r->active);
        if (r->active != WHEEL_MIDDLE && t->follow_pct) {
            // Finish an accepted tap promptly. Once repeating, settle the
            // last fraction within debounce, without adding another step.
            bool repeated = s->next_repeat_ms > s->pressed_ms + WHEEL_REPEAT_MS;
            int64_t end = up + (repeated ? WHEEL_DEBOUNCE_MS : WHEEL_STEP_MS);
            if (t->brightness_until_ms > end) t->brightness_until_ms = end;
        }
        if (r->active == WHEEL_MIDDLE && !r->adjusting && up - s->pressed_ms >= WHEEL_LONG_MS)
            temperature(s, t, s->pressed_ms + WHEEL_LONG_MS);
        if (s->stable & r->active) return;
        r->held_ms = up - s->pressed_ms;
        r->release_ms = now - up;
        if (r->release_ms > r->worst_release_ms) r->worst_release_ms = r->release_ms;
        if (r->active == WHEEL_MIDDLE && !r->adjusting) {
            light_change(t, LIGHT_TOGGLE, 0);
            ++r->taps;
        }
        r->active = 0;
        r->adjusting = false;
        if (keys || s->stable) wheel_cancel(s);
        return;
    }
    if (r->active == WHEEL_MIDDLE) {
        temperature(s, t, now);
    } else if (!s->at_limit && now >= s->next_repeat_ms) {
        int64_t due = 1 + (now - s->next_repeat_ms) / WHEEL_STEP_MS;
        s->next_repeat_ms += due * WHEEL_STEP_MS;
        r->repeats += brightness(s, t, due > 100 ? 100 : (unsigned)due, now);
    }
}

void wheel_scan(wheel_t *s, light_target_t *t, unsigned keys, int64_t now)
{
    update(s, t, keys & WHEEL_MASK, now);
    s->report.intent = *t;
}
