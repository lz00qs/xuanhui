#include <stdatomic.h>
#include "settings-policy.h"

// A single atomic owner covers OTA reception, partition switch and the
// pending-restart interval. A reset can only terminate by a clean boot.
static atomic_int owner;
static atomic_uint ota_generation;

xh_operation_t xh_operation(void) { return atomic_load(&owner); }
unsigned xh_ota_generation(void) { return atomic_load(&ota_generation); }

bool xh_claim(xh_operation_t op)
{
    int expected = XH_NORMAL;
    if (op != XH_UPDATING && op != XH_RESETTING && op != XH_SWITCHING) return false;
    if (!atomic_compare_exchange_strong(&owner, &expected, op)) return false;
    if (op == XH_UPDATING) atomic_fetch_add(&ota_generation, 1);
    return true;
}

void xh_ota_failed(void)
{
    int expected = XH_UPDATING;
    atomic_compare_exchange_strong(&owner, &expected, XH_NORMAL);
}

void xh_finish_switch(void)
{
    int expected = XH_SWITCHING;
    atomic_compare_exchange_strong(&owner, &expected, XH_NORMAL);
}

// Fixed-width schema independent of C padding. Low six bytes contain
// signature, version, percentage, Kelvin (LE) and direction biased by 1.
static uint16_t checksum(uint64_t raw)
{
    uint16_t crc = 0xffff;
    for (int i = 0; i < 6; ++i) {
        crc ^= (raw & 255) << 8;
        for (int bit = 0; bit < 8; ++bit)
            crc = (crc << 1) ^ ((crc & 0x8000) ? 0x1021 : 0);
        raw >>= 8;
    }
    return crc;
}

uint64_t pref_encode(preference_t p)
{
    if (!p.pct || p.pct > 100 || p.k < LIGHT_WARM_K || p.k > LIGHT_COOL_K ||
        p.direction < -1 || p.direction > 1) return 0;
    uint64_t v = 0x014c | ((uint64_t)p.pct << 16) | ((uint64_t)p.k << 24) |
                 ((uint64_t)(p.direction + 1) << 40);
    return v | ((uint64_t)checksum(v) << 48);
}

bool pref_decode(uint64_t raw, preference_t *out)
{
    *out = (preference_t)XH_PREF_DEFAULT;
    preference_t p = {.pct = (uint8_t)(raw >> 16), .k = (uint16_t)(raw >> 24),
                      .direction = (int)(uint8_t)(raw >> 40) - 1};
    if (!raw || pref_encode(p) != raw) return false;
    *out = p;
    return true;
}

static bool same(preference_t a, preference_t b)
{
    return a.pct == b.pct && a.k == b.k && a.direction == b.direction;
}

bool pref_due(pref_tracker_t *s, preference_t p, bool adjusting, int64_t now)
{
    if (!same(p, s->candidate) || adjusting || now < s->since) s->since = now;
    s->candidate = p;
    s->pending = !same(p, s->stored);
    return s->pending && !adjusting && now - s->since >= SAVE_STABLE_MS;
}

bool reset_flash(unsigned ms)
{
    return ms >= SW1_CONFIRM_MS && ms < SW1_HINT_END_MS &&
           (ms - SW1_CONFIRM_MS) % SW1_FLASH_PERIOD_MS < SW1_FLASH_MS;
}

static reset_event_t cancel(reset_button_t *s, reset_event_t why)
{
    s->report.phase = RESET_WAIT;
    s->report.result = why;
    ++s->report.cancelled;
    return why;
}

reset_event_t reset_scan(reset_button_t *s, bool down, bool allowed, bool rehearsal, int64_t now)
{
    reset_report_t *r = &s->report;
    if (r->phase == RESET_DONE) return RESET_NONE;
    if (!s->initialized || now < s->last || !allowed) {
        s->initialized = true;
        s->edge = now;
        s->down = down;
        s->last = now;
        if (r->phase == RESET_HELD || r->phase == RESET_RELEASE) return cancel(s, RESET_BLOCKED);
        r->phase = RESET_WAIT;
        return RESET_NONE;
    }
    s->last = now;
    if (down != s->down) {
        s->edge = now;
        s->down = down;
    }
    int64_t stable = now - s->edge;
    switch (r->phase) {
    case RESET_WAIT:
        if (!down && stable >= SW1_RELEASE_MS) {
            s->pair_only = false;
            r->phase = RESET_READY;
        }
        break;
    case RESET_READY:
        // Do not lose the emergency-stop latch to a bouncing down edge.
        if (!down && stable >= SW1_RELEASE_MS) s->pair_only = false;
        if (!down || stable < SW1_DOWN_MS) break;
        s->pressed = s->edge;
        r->held_ms = stable;
        r->rehearsal = rehearsal;
        r->phase = RESET_HELD;
        r->result = RESET_NONE;
        break;
    case RESET_HELD:
        // Freeze duration at the first up sample. A press starting during
        // boot or used to stop the lamp can never become a factory reset.
        r->held_ms = now - s->pressed > UINT32_MAX ? UINT32_MAX : now - s->pressed;
        if ((s->pressed < SW1_BOOT_GUARD_MS && r->held_ms >= SW1_PAIR_MIN_MS) ||
            (s->pair_only && r->held_ms > SW1_PAIR_MAX_MS)) return cancel(s, RESET_BLOCKED);
        if (!down) {
            s->released = now;
            r->phase = RESET_RELEASE;
        }
        if (r->held_ms >= SW1_CONFIRM_MS && r->result != RESET_FIVE)
            return r->result = RESET_FIVE;
        break;
    case RESET_RELEASE:
        if (down && stable >= SW1_DOWN_MS) return cancel(s, RESET_BOUNCE);
        if (down || stable < SW1_RELEASE_MS) break;
        if (s->released - s->pressed < SW1_CONFIRM_MS) {
            r->phase = RESET_READY;
            ++r->cancelled;
            return r->result = RESET_EARLY;
        }
        if (now - s->pressed < SW1_HINT_END_MS) break;
        if (r->rehearsal) {
            r->phase = RESET_READY;
            ++r->simulated;
            return r->result = RESET_SIMULATED;
        }
        r->phase = RESET_DONE;
        return r->result = RESET_EXECUTE;
    case RESET_DONE:
        break;
    }
    return RESET_NONE;
}

const char *reset_event_name(reset_event_t e)
{
    static const char *const names[] = {"none", "five", "early", "bounce", "rehearsal",
                                        "execute", "blocked"};
    return (unsigned)e < sizeof(names)/sizeof(names[0]) ? names[e] : "unknown";
}
