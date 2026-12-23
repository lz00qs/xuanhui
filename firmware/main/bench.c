#include <string.h>
#include "bench.h"

enum {
    STABLE_MS = 1500, KEYS_UP_MS = 250, MAX_PD_AGE_MS = 300, MAX_TICK_MS = 80,
    ARM_MS = 120000, PRESS_MS = 40, RELEASE_MS = 40, HOLD_MS = 1200,
    SETTLE_MS = 500, COOLDOWN_MS = 5000, GUARD_MARGIN_MS = 250,
    SCRIPT_MS = 4500, FADE_END_MS = SCRIPT_MS - 180
};

typedef struct {
    const char *name;
    unsigned warm, cool, duration_ms;
    bench_mode_t prerequisite;
} preset_t;

static const preset_t presets[BENCH_MODE_COUNT] = {
    [BENCH_NONE]   = {.name = "none"},
    [BENCH_STOP]   = {.name = "stop"},
    [BENCH_BOOST]  = {"boost",   0,   0, 5000, BENCH_NONE},
    [BENCH_COOL2]  = {"cool2",   0, 163, 1000, BENCH_BOOST},
    [BENCH_WARM2]  = {"warm2", 163,   0, 1000, BENCH_BOOST},
    [BENCH_COOL10] = {"cool10",  0, 819, 5000, BENCH_COOL2},
    [BENCH_WARM10] = {"warm10",819,   0, 5000, BENCH_WARM2},
    [BENCH_MIX]    = {"mix",     0,   0, SCRIPT_MS, BENCH_BOOST},
    [BENCH_SWEEP]  = {"sweep",   0,   0, SCRIPT_MS, BENCH_MIX},
    [BENCH_REVERSE]= {"reverse", 0,   0, SCRIPT_MS, BENCH_MIX},
    [BENCH_LOCAL]  = {"local",   0,   0, SCRIPT_MS, BENCH_BOOST},
    [BENCH_HINTS]  = {"hints",   0,   0, SCRIPT_MS, BENCH_BOOST},
};

const char *bench_mode_name(bench_mode_t mode)
{
    return (unsigned)mode < BENCH_MODE_COUNT ? presets[mode].name : "invalid";
}

const char *bench_state_name(bench_state_t state)
{
    static const char *const names[] = {"idle", "armed", "settling", "lit", "fault"};
    return (unsigned)state < sizeof(names) / sizeof(names[0]) ? names[state] : "invalid";
}

bool bench_allowed(const bench_report_t *r, bench_command_t cmd)
{
    if (cmd.mode == BENCH_STOP) return true;
    if (!r->ready || r->state != BENCH_IDLE || (unsigned)cmd.mode >= BENCH_MODE_COUNT ||
        cmd.mode < BENCH_BOOST || cmd.standby_mv < 19000 || cmd.standby_mv > 21000)
        return false;
    bench_mode_t need = presets[cmd.mode].prerequisite;
    return !need || (r->completed & (1U << need));
}

static bool fixture_pd(const pd_status_t *s, int64_t now)
{
    // The four fixed PDOs all advertise 3 A. The ACK cannot identify VBUS.
    static const uint16_t rails[] = {5000, 9000, 15000, 20000};
    if ((s->state != PD_AMBIGUOUS && s->state != PD_UNPROVEN && s->state != PD_INFERRED) ||
        s->sampled_ms <= 0 || s->sampled_ms > now || now - s->sampled_ms >= MAX_PD_AGE_MS ||
        s->raw.address != 0x22 || (s->raw.protocol & PD_PROTOCOL_MASK) != PD_ACTIVE ||
        s->requested_mv != 20000 || s->available_ma != 3000 || s->raw.current_50ma != 60 ||
        s->caps.outside_spr_guarantee || s->caps.best != 4 || s->caps.count < 4 ||
        s->caps.count > PD_MAX_OBJECTS) return false;
    for (unsigned i = 0; i < s->caps.count; ++i) {
        pd_pdo_t obj = s->caps.objects[i];
        if (i >= 4) {
            if (obj.filter != PDO_NOT_FIXED) return false;
        } else if (obj.mv != rails[i] || obj.ma != 3000 || obj.filter != PDO_ELIGIBLE)
            return false;
    }
    return true;
}

static void finish(bench_t *b, power_report_t *p, int64_t now, const char *reason,
                   bool fault, bool done)
{
    bench_report_t *r = &b->report;
    if (p->released || !p->feedback_valid || p->feedback.en || p->feedback.warm || p->feedback.cool) {
        if (board_off() != ESP_OK) fault = true;
        if (p->released && !bench_guard_stop()) fault = true;
        b->cooldown_until = now + COOLDOWN_MS;
    }
    p->warm = p->cool = 0;
    p->request = (power_request_t){0};
    if (p->limit.reason == POWER_FIXTURE) p->limit = (power_limit_t){.reason = POWER_OFF};
    p->light = (light_frame_t){.target = XH_LIGHT_DEFAULT_TARGET, .cct_k = LIGHT_DEFAULT_K};
    p->released = false;
    p->state = fault ? POWER_BOARD_FAULT : POWER_IDLE;
    r->ready = false;
    r->arm_until = 0;
    r->state = fault ? BENCH_FAULT : BENCH_IDLE;
    r->result = fault ? "board_fault" : reason;
    if (done && !fault) r->completed |= 1U << r->mode;
    if (fault || !done) r->completed = 0;
}

static light_target_t script_target(bench_mode_t mode, int64_t ms)
{
    light_target_t t = XH_LIGHT_DEFAULT_TARGET;
    light_change(&t, LIGHT_BRIGHTNESS, 25);
    if (mode == BENCH_SWEEP)
        light_change(&t, LIGHT_CCT, ms < 1300 ? LIGHT_WARM_K : ms < 2650 ? 4000 : LIGHT_COOL_K);
    // Two reversals while fading out, without making a second physical
    // press ambiguous. A real button always aborts the live experiment.
    bool dip = mode == BENCH_REVERSE && ((ms >= 1100 && ms < 1300) ||
                                         (ms >= 2300 && ms < 2500));
    light_change(&t, LIGHT_POWER, !dip && ms < FADE_END_MS - LIGHT_OFF_MS);
    return t;
}

static light_target_t local_target(const power_report_t *p, int64_t ms)
{
    light_target_t t = p->wheel.intent;
    // Half the perceptual setting for the fixture. 50% maps to the proven
    // 25% script, and even 100% stays under the independent count ceiling.
    unsigned pct = (t.brightness_pct + 1) / 2;
    t.brightness_pct = pct > 27 ? 27 : pct;
    if (ms >= FADE_END_MS - LIGHT_OFF_MS) light_change(&t, LIGHT_POWER, 0);
    return t;
}

static void observe(bench_t *b, const board_feedback_t *f)
{
    bench_report_t *r = &b->report;
    if (f->warm > r->seen_warm) r->seen_warm = f->warm;
    if (f->cool > r->seen_cool) r->seen_cool = f->cool;
    if (f->warm + f->cool > r->peak_total) r->peak_total = f->warm + f->cool;
    r->both_seen |= f->warm && f->cool;
    if (f->warm != b->last_warm || f->cool != b->last_cool) ++r->changes;
    b->last_warm = f->warm;
    b->last_cool = f->cool;
    r->zero_tail = r->pwm_ms >= FADE_END_MS && r->peak_total && !f->warm && !f->cool;
}

static bool short_press(bench_t *b, bench_keys_t keys, int64_t now)
{
    if (keys == KEY_MIDDLE) {
        if (!b->pressed) b->pressed_at = now;
        b->pressed = true;
        b->released_at = 0;
    } else if (b->pressed) {
        if (!b->released_at) b->released_at = now;
        if (now - b->released_at >= RELEASE_MS) {
            b->pressed = false;
            return b->released_at - b->pressed_at >= PRESS_MS;
        }
    }
    return false;
}

void bench_step(bench_t *b, power_report_t *p, const pd_status_t *pd,
                bench_command_t cmd, bench_keys_t keys, int64_t now)
{
    bench_report_t *r = &b->report;
    bool missed = now < p->updated_ms || now - p->updated_ms > MAX_TICK_MS;
    p->updated_ms = now;
    p->pd_sample_ms = pd->sampled_ms;
    p->pd_state = pd->state;
    p->feedback_valid = board_feedback(&p->feedback) == ESP_OK;
    if (r->state == BENCH_FAULT) return;
    if (!p->feedback_valid || p->feedback.warm != p->warm || p->feedback.cool != p->cool ||
        (!p->released && p->feedback.en)) {
        finish(b, p, now, "readback", true, false);
        return;
    }
    if (!r->result) {
        r->result = "boot";
        p->light = (light_frame_t){.target = XH_LIGHT_DEFAULT_TARGET, .cct_k = LIGHT_DEFAULT_K};
    }
    if (p->released) {
        r->saw_en |= p->feedback.en;
        r->en_ms = now - b->enabled_at;
        if (r->state == BENCH_LIT) {
            r->pwm_ms = now - b->lit_at;
            observe(b, &p->feedback);
        }
    }
    if (keys != KEYS_UP) b->keys_since = now;
    bool valid = fixture_pd(pd, now);
    bool changed = !valid || !b->tracking || missed || b->pd_state != pd->state ||
                   memcmp(&pd->raw, &b->source, sizeof(b->source));
    if (changed) {
        b->tracking = valid;
        b->source = pd->raw;
        b->pd_state = pd->state;
        b->stable_since = now;
        r->completed = 0;
    }
    if (cmd.mode == BENCH_STOP || (r->state != BENCH_IDLE && changed)) {
        finish(b, p, now, cmd.mode == BENCH_STOP ? "cancelled" :
               missed ? "late_tick" : "pd_changed", false, false);
        return;
    }
    if (r->state == BENCH_IDLE) {
        if (p->wheel.intent.brightness_pct) {
            p->light.target.brightness_pct = p->wheel.intent.brightness_pct;
            p->light.target.cct_k = p->light.cct_k = p->wheel.intent.cct_k;
        }
        r->ready = valid && now - b->stable_since >= STABLE_MS &&
                   now - b->keys_since >= KEYS_UP_MS && now >= b->cooldown_until;
        if (!cmd.mode) return;
        if (!bench_allowed(r, cmd) || cmd.issued_ms > now || now - cmd.issued_ms > MAX_TICK_MS) {
            r->result = "rejected";
            return;
        }
        b->pressed = false;
        r->mode = cmd.mode;
        if (cmd.mode == BENCH_HINTS) r->reset_inhibited = true;
        r->cancel_keys = 0;
        r->standby_mv = cmd.standby_mv;
        r->arm_until = now + ARM_MS;
        r->state = BENCH_ARMED;
        r->ready = false;
        r->result = "waiting_button";
        r->en_ms = r->pwm_ms = r->seen_cool = r->seen_warm = 0;
        r->saw_en = false;
        r->both_seen = r->zero_tail = false;
        r->peak_total = r->changes = b->last_warm = b->last_cool = 0;
        b->light = (light_control_t){0};
        return;
    }
    const preset_t *test = &presets[r->mode];
    bool local = r->mode == BENCH_LOCAL;
    bool hints = r->mode == BENCH_HINTS;
    if (r->state == BENCH_ARMED) {
        unsigned forbidden = hints ? WHEEL_MASK : local ? BOARD_BOOT : (unsigned)~KEY_MIDDLE;
        // A stray wheel tap before the SW1 gesture cannot enable the boost.
        // While SW1 is held or the rail is live, any wheel input aborts.
        if (hints && !b->pressed && !(keys & BOARD_BOOT) && now < r->arm_until &&
            (keys & WHEEL_MASK)) return;
        if (now >= r->arm_until || (keys & forbidden) ||
            (!hints && b->pressed && now - b->pressed_at >= HOLD_MS)) {
            r->cancel_keys = keys;
            finish(b, p, now, now >= r->arm_until ? "expired" : "key_cancel", false, false);
            return;
        }
        if (hints) {
            if (p->reset.rehearsal && p->reset.phase == RESET_HELD) b->pressed = true;
            if (p->reset.rehearsal && p->reset.phase == RESET_READY &&
                p->reset.result == RESET_EARLY && b->pressed) {
                finish(b, p, now, "hint_cancel", false, false);
                return;
            }
            if (!p->reset.rehearsal || p->reset.phase != RESET_HELD ||
                p->reset.held_ms < SW1_PREPARE_MS) return;
        } else if (local ? !p->wheel.intent.on : !short_press(b, keys, now)) return;
        unsigned total = test->duration_ms + (r->mode == BENCH_BOOST ? 0 : SETTLE_MS);
        if (!bench_guard_start(total + GUARD_MARGIN_MS)) {
            finish(b, p, now, "guard", true, false);
            return;
        }
        p->released = true;
        if (board_release_en() != ESP_OK) {
            finish(b, p, now, "release", true, false);
            return;
        }
        ++r->starts;
        r->arm_until = 0;
        r->state = BENCH_SETTLE;
        r->result = "boost";
        p->state = POWER_STARTING;
        if (r->mode >= BENCH_MIX && !hints) {
            light_target_t t = local ? local_target(p, 0) : script_target(r->mode, 0);
            light_tick(&b->light, t, now, false, 0, 0, 0);
            p->light = b->light.frame;
        }
        b->enabled_at = now;
        return;
    }
    bool abort_key = hints ? (keys & WHEEL_MASK) != 0 : local ? (keys & BOARD_BOOT) != 0 : keys != KEYS_UP;
    if (abort_key || !p->feedback.en) {
        r->cancel_keys = keys;
        finish(b, p, now, abort_key ? "key_stop" : "en_lost", false, false);
        return;
    }
    if (hints && (!p->reset.rehearsal || p->reset.phase == RESET_WAIT ||
                  p->reset.phase == RESET_DONE || p->reset.result == RESET_EARLY)) {
        finish(b, p, now, "hint_cancel", false, false);
        return;
    }
    if (local && !p->wheel.intent.on && !p->warm && !p->cool && !p->light.fading) {
        r->zero_tail = true;
        finish(b, p, now, "local_off", false, true);
        return;
    }
    bool script = r->mode >= BENCH_MIX;
    if ((r->mode == BENCH_BOOST ? r->en_ms : r->pwm_ms) >= test->duration_ms) {
        bool ok = !script || ((local || r->both_seen) && r->zero_tail && r->changes >= 4);
        finish(b, p, now, ok ? "completed" : "incomplete", false, ok);
        return;
    }
    if (r->mode == BENCH_BOOST || r->en_ms < SETTLE_MS) return;
    if (r->state != BENCH_LIT) {
        b->lit_at = now;
        r->state = BENCH_LIT;
        r->result = script ? "light_curve" : "pwm";
    }
    power_request_t req = {.on = true, .warm = test->warm, .cool = test->cool};
    if (hints) {
        bool pulse = p->reset.phase == RESET_HELD && reset_flash(p->reset.held_ms);
        req = light_mix(&light_curve, pulse ? SW1_HINT_PCT : 0, LIGHT_DEFAULT_K,
                        BENCH_MIN_COUNTS, BENCH_MIN_COUNTS);
        p->light = (light_frame_t){.target = XH_LIGHT_DEFAULT_TARGET, .cct_k = LIGHT_DEFAULT_K,
            .level_pct = pulse ? SW1_HINT_PCT : 0, .warm = req.warm, .cool = req.cool};
    } else if (script) {
        light_target_t t = local ? local_target(p, r->pwm_ms) : script_target(r->mode, r->pwm_ms);
        req = light_tick(&b->light, t, now, true,
                         BENCH_MIN_COUNTS, BENCH_MIN_COUNTS, p->warm + p->cool);
        p->light = b->light.frame;
    }
    if (!power_bench_output(p, req)) finish(b, p, now, "pwm", true, false);
}
