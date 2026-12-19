#include <string.h>
#include "pd_policy.h"

enum { STABLE_MS = 200, SETTLE_MS = 350, VERIFY_MS = 1500, MAX_WRITES = 3 };

int pd_voltage_code(uint16_t mv)
{
    // CH224DS1 V2.1, table 5-3. Never emit 5 (EPR), 6 (PPS) or 7 (AVS).
    static const uint16_t fixed[] = {5000, 9000, 12000, 15000, 20000};
    for (size_t i = 0; i < sizeof(fixed) / sizeof(fixed[0]); ++i)
        if (mv == fixed[i]) return (int)i;
    return -1;
}

uint32_t pd_mw(pd_pdo_t pdo)
{
    return (uint32_t)pdo.mv * pdo.ma / 1000U;
}

static uint32_t le32(const uint8_t *p)
{
    return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint32_t crc32(const uint8_t *p, size_t length)
{
    uint32_t crc = UINT32_MAX;
    while (length--) {
        crc ^= *p++;
        for (unsigned i = 0; i < 8; ++i)
            crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320U : 0);
    }
    return ~crc;
}

bool pd_decode(const uint8_t *data, size_t length, pd_caps_t *out)
{
    *out = (pd_caps_t){0};
    if (!data || length < 2 || length > PD_CAP_BYTES) return false;
    // SPR SOP Source_Capabilities: source role, non-extended, type 1,
    // NDO little-endian words and the wire CRC. Ignore bytes after this frame.
    unsigned n = (data[1] >> 4) & 7;
    size_t end = 2 + 4 * n;
    if ((data[1] & 0x81) != 1 || (data[0] & 31) != 1 || (data[0] >> 6) == 3 ||
        !n || length < end + 4 || le32(data + end) != crc32(data, end)) return false;

    pd_caps_t caps = {.count = n};
    uint16_t last_mv = 0;
    bool past_fixed = false;
    for (unsigned i = 0; i < n; ++i) {
        uint32_t word = le32(data + 2 + i * 4);
        pd_pdo_t *p = &caps.objects[i];
        if (!word || word == UINT32_MAX) return false;
        if (word >> 30) {
            if (i == 0) return false;
            past_fixed = true;
            p->filter = PDO_NOT_FIXED;
            continue;
        }
        p->mv = ((word >> 10) & 1023U) * 50U;
        p->ma = (word & 1023U) * 10U;
        if (past_fixed || (!i && p->mv != 5000) || p->mv <= last_mv || p->mv > 20000 ||
            !p->ma || p->ma > 5000) return false;
        last_mv = p->mv;
        // The manual only promises a complete SPR table below 100 W.
        // An intact frame can still identify a safer alternative, never a budget.
        if (pd_mw(*p) >= 100000) caps.outside_spr_guarantee = true;
        if (p->ma > PD_LIMIT_MA) p->filter = PDO_OVER_CURRENT;
        else if (pd_voltage_code(p->mv) < 0) p->filter = PDO_UNSUPPORTED_VOLTAGE;
        if (p->filter != PDO_ELIGIBLE) continue;
        // Highest power also maximizes headroom over 30 W or minimizes the shortfall.
        if (!caps.best || pd_mw(*p) >= pd_mw(caps.objects[caps.best - 1])) caps.best = i + 1;
    }
    *out = caps;
    return true;
}

static void invalidate(pd_status_t *s, pd_state_t state)
{
    s->state = state;
    s->floor_mv = s->inferred_mv = 0;
}

void pd_expire(pd_status_t *s, int64_t now)
{
    if (s->raw.address && now - s->sampled_ms >= PD_STALE_MS) {
        invalidate(s, PD_STALE);
        s->available_ma = s->requested_mv = 0;
        s->caps = (pd_caps_t){0};
    }
}

static void clear_session(pd_machine_t *m)
{
    m->status.requested_mv = m->status.attempts = 0;
    m->samples = 0;
    // Keep the minimum interval between writes even across link flaps.
}

static uint8_t message_id(const pd_sample_t *s)
{
    return (s->caps[1] >> 1) & 7;
}

// PDOs use 10 mA units. The manual does not specify how 0x50 rounds to 50 mA.
bool pd_current_matches(uint16_t ma, uint16_t reported)
{
    return ma + 50 > reported && ma < reported + 50;
}

uint16_t pd_step(pd_machine_t *m, const pd_sample_t *sample, int64_t now)
{
    pd_status_t *s = &m->status;
    if (s->raw.address && now - s->sampled_ms >= PD_STALE_MS) clear_session(m);
    invalidate(s, PD_SETTLING);
    s->available_ma = 0;
    s->caps = (pd_caps_t){0};
    if (!sample) {
        clear_session(m);
        s->raw = (pd_sample_t){0};
        s->state = PD_IO_ERROR;
        return 0;
    }
    s->raw = *sample;
    s->sampled_ms = now;
    // Table 5-3 reserves bits 7:5. Our CH224Q reports 0x88 on a 5 V PD source.
    uint8_t protocol = sample->protocol & PD_PROTOCOL_MASK;
    if ((protocol & PD_ACTIVE) && sample->current_50ma <= 100)
        s->available_ma = (uint16_t)sample->current_50ma * 50U;
    if ((protocol & (PD_EPR | PD_QC2 | PD_QC3)) || !(protocol & PD_ACTIVE)) {
        s->state = protocol & (PD_EPR | PD_QC2 | PD_QC3) ? PD_UNSUPPORTED : PD_NO_LINK;
        // A short PD gap can be a renegotiation. It is never evidence by itself.
        if (!protocol && s->requested_mv && now - m->sent_ms < VERIFY_MS) m->samples = 0;
        else clear_session(m);
        return 0;
    }
    if (!pd_decode(sample->caps, sizeof(sample->caps), &s->caps)) {
        clear_session(m);
        s->state = PD_BAD_CAPS;
        return 0;
    }
    if (!s->caps.best || !s->available_ma) {
        clear_session(m);
        s->state = !s->caps.best ? PD_NO_CHOICE : PD_BAD_CURRENT;
        return 0;
    }
    const pd_pdo_t target = s->caps.objects[s->caps.best - 1];
    // A changed source list is a new offer even if 0x50 did not move.
    if (sample->address != m->previous.address ||
        memcmp(sample->caps + 2, m->previous.caps + 2, s->caps.count * 4) ||
        (sample->caps[1] >> 4) != (m->previous.caps[1] >> 4)) clear_session(m);
    if (!m->samples || sample->current_50ma != m->previous.current_50ma ||
        protocol != (m->previous.protocol & PD_PROTOCOL_MASK) ||
        memcmp(sample->caps, m->previous.caps, 2)) {
        m->stable_since = now;
        m->samples = 0;
    }
    m->previous = *sample;
    if (m->samples < 3) ++m->samples;
    if (s->available_ma > PD_LIMIT_MA) s->state = PD_OVER_LIMIT;
    if (m->samples < 3 || now - m->stable_since < STABLE_MS) return 0;

    if (s->requested_mv) {
        int64_t elapsed = now - m->sent_ms;
        bool fresh = message_id(sample) != m->previous_id ||
                     sample->current_50ma != m->previous_current;
        if (elapsed < SETTLE_MS || (elapsed < VERIFY_MS && (!fresh || target.ma != s->available_ma))) {
            if (s->available_ma <= PD_LIMIT_MA) s->state = PD_VERIFYING;
            return 0;
        }
        if (pd_current_matches(target.ma, s->available_ma)) {
            // Avoid repeated requests for a plausible rounded result. A partial
            // match alone cannot support a voltage or current budget.
            if (s->available_ma != target.ma) {
                s->state = PD_UNPROVEN;
                return 0;
            }
            // 0x50 has only 50 mA resolution. Do not use it to identify two
            // nearby ratings, even if one happens to be an exact match.
            unsigned matches = 0;
            uint16_t lowest = 0;
            bool unsafe = s->caps.outside_spr_guarantee;
            for (unsigned i = 0; i < s->caps.count; ++i) {
                pd_pdo_t p = s->caps.objects[i];
                if (!p.mv || !pd_current_matches(p.ma, s->available_ma)) continue;
                if (p.filter != PDO_ELIGIBLE || p.ma < s->available_ma) unsafe = true;
                if (!matches++) lowest = p.mv;
            }
            s->state = !fresh || unsafe ? PD_UNPROVEN : matches == 1 ? PD_INFERRED : PD_AMBIGUOUS;
            if (s->state == PD_INFERRED) s->inferred_mv = target.mv;
            if (fresh && !unsafe) s->floor_mv = lowest;
            return 0;
        }
        s->state = s->available_ma > PD_LIMIT_MA ? PD_OVER_LIMIT : PD_FALLBACK;
    } else if (s->attempts) s->state = PD_WRITE_ERROR;
    if (m->pause_requests || now < m->retry_ms || s->attempts >= MAX_WRITES) return 0;
    s->state = PD_REQUESTING;
    ++s->attempts;
    m->retry_ms = now + (1000 << s->attempts);
    return target.mv;
}

void pd_write_result(pd_machine_t *m, bool ack, int64_t now)
{
    pd_status_t *s = &m->status;
    s->requested_mv = ack ? s->caps.objects[s->caps.best - 1].mv : 0;
    m->previous_id = message_id(&s->raw);
    m->previous_current = s->raw.current_50ma;
    m->sent_ms = now;
    m->samples = 0;
    invalidate(s, ack ? PD_VERIFYING : PD_WRITE_ERROR);
}

const char *pd_state_name(pd_state_t state)
{
    static const char *const names[] = {
        "starting", "no_pd", "unsupported_protocol", "bad_caps", "bad_current", "no_choice",
        "settling", "requesting", "verifying", "unproven", "ambiguous", "inferred",
        "fallback", "over_limit", "i2c_error", "write_error", "stale", "board_error",
    };
    return names[state];
}

const char *pd_filter_name(pd_filter_t reason)
{
    static const char *const names[] = {"eligible", "not_fixed", "voltage", "over_3a"};
    return names[reason];
}
