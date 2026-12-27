#include <string.h>
#include "light-api.h"
#ifndef XH_LOAD_BENCH
#include "lamp-control.h"
#endif

// Deliberately small JSON subset. Only three literal names and positive
// decimal integers / booleans. No recursive descent, floats or C-string
// truncation of an escaped NUL. The cursor is bounded by the HTTP byte count.
typedef struct {
    const char *p, *end;
} cursor_t;

static void skip_space(cursor_t *s)
{
    while (s->p < s->end && (*s->p == ' ' || *s->p == '\r' || *s->p == '\n' || *s->p == '\t'))
        ++s->p;
}

static bool take(cursor_t *s, const char *literal)
{
    skip_space(s);
    size_t n = strlen(literal);
    if ((size_t)(s->end - s->p) < n || memcmp(s->p, literal, n)) return false;
    s->p += n;
    return true;
}

static bool integer(cursor_t *s, unsigned *field, unsigned low, unsigned high)
{
    if (*field || !take(s, ":")) return false;
    skip_space(s);
    if (s->p == s->end || *s->p < '1' || *s->p > '9') return false;
    unsigned n = 0;
    while (s->p < s->end && *s->p >= '0' && *s->p <= '9') {
        n = 10 * n + (*s->p++ - '0');
        if (n > high) return false;
    }
    if (n < low) return false;
    *field = n;
    return true;
}

bool light_parse(const char *data, size_t len, light_patch_t *out)
{
    if (!data || !len || len > LIGHT_BODY_MAX) return false;
    cursor_t s = {data, data + len};
    light_patch_t patch = {0};
    if (!take(&s, "{")) return false;
    do {
        if (take(&s, "\"on\"")) {
            if (patch.set_on || !take(&s, ":")) return false;
            patch.set_on = true;
            if (take(&s, "true")) patch.on = true;
            else if (!take(&s, "false")) return false;
        } else if (take(&s, "\"brightness\"")) {
            if (!integer(&s, &patch.brightness, 1, 100)) return false;
        } else if (take(&s, "\"cct_k\"")) {
            if (!integer(&s, &patch.cct_k, LIGHT_WARM_K, LIGHT_COOL_K)) return false;
        } else return false;
    } while (take(&s, ","));
    if (!take(&s, "}")) return false;
    skip_space(&s);
    if (s.p != s.end) return false;
    *out = patch;
    return true;
}

static const char *protocol(const pd_status_t *s)
{
    if (!s->raw.address || s->state == PD_STALE) return "unknown";
    unsigned bits = s->raw.protocol & PD_PROTOCOL_MASK;
    if (bits & PD_EPR) return "epr";
    if (bits == PD_ACTIVE) return "pd";
    if (bits == PD_QC2) return "qc2";
    if (bits == PD_QC3) return "qc3";
    if (bits == PD_BC) return "bc";
    return "unknown";
}

// All keys here are static literals. Keep them in flash instead of allocating
// a separate copy for every response to the light poll.
static cJSON *field(cJSON *o, const char *name, cJSON *item)
{
    if (item && cJSON_AddItemToObjectCS(o, name, item)) return item;
    cJSON_Delete(item);
    return NULL;
}

static bool number(cJSON *o, const char *name, bool valid, unsigned value)
{
    return field(o, name, valid ? cJSON_CreateNumber(value) : cJSON_CreateNull()) != NULL;
}

static bool output_fields(cJSON *root, const light_view_t *v, bool fresh)
{
    const power_report_t *p = &v->output;
    bool lit = p->feedback.en && (p->feedback.warm || p->feedback.cool);
#ifdef XH_APP_TEST
    const char *source = "simulated";
#else
    const char *source = "gpio_ledc";
#endif
    cJSON *o = field(root, "output", cJSON_CreateObject());
    return o && field(o, "applied_version", cJSON_CreateNumber(v->applied_version)) &&
           field(o, "sample_ms", cJSON_CreateNumber(p->updated_ms)) &&
           field(o, "fixture", cJSON_CreateBool(v->fixture)) &&
           field(o, "state", cJSON_CreateString(fresh || p->state == POWER_BOARD_FAULT ?
                                               power_state_name(p->state) : "unavailable")) &&
           field(o, "source", cJSON_CreateString(fresh ? source : "unknown")) &&
           field(o, "en", fresh ? cJSON_CreateBool(p->feedback.en) : cJSON_CreateNull()) &&
           field(o, "active", fresh ? cJSON_CreateBool(lit) : cJSON_CreateNull()) &&
           number(o, "warm_count", fresh, p->feedback.warm) &&
           number(o, "cool_count", fresh, p->feedback.cool) &&
           field(o, "period", cJSON_CreateNumber(POWER_PERIOD)) &&
           field(o, "measured_brightness", cJSON_CreateNull());
}

static bool supply_fields(cJSON *root, const light_view_t *v, bool fresh, int64_t now)
{
    const power_report_t *p = &v->output;
    const power_limit_t *l = &p->limit;
    pd_status_t s = v->supply;
    pd_expire(&s, now);
    bool valid = fresh && s.state != PD_STALE && p->state != POWER_BOARD_FAULT;
    bool model = valid && l->model.verified;
    const char *reason = p->state == POWER_BOARD_FAULT ? "board_fault" :
                         !fresh ? "unavailable" : !valid ? "stale" : power_reason_name(l->reason);
    const char *confidence = !model ? "none" :
                             s.state == PD_AMBIGUOUS ? "conservative_floor" : "inferred";
    unsigned position = s.caps.best;
    const pd_pdo_t *pdo = position && position <= s.caps.count && position <= PD_MAX_OBJECTS ?
                          &s.caps.objects[position - 1] : NULL;
    bool requested = pdo && s.requested_mv && s.requested_mv == pdo->mv;
    cJSON *o = field(root, "power", cJSON_CreateObject());
    return o && field(o, "protocol", cJSON_CreateString(protocol(&s))) &&
           field(o, "pd_state", cJSON_CreateString(pd_state_name(s.state))) &&
           number(o, "requested_position", requested, position) &&
           number(o, "requested_mv", s.requested_mv, s.requested_mv) &&
           number(o, "advertised_mw", requested, requested ? pd_mw(*pdo) : 0) &&
           number(o, "available_ma", s.available_ma, s.available_ma) &&
           number(o, "inferred_mv", s.inferred_mv, s.inferred_mv) &&
           number(o, "nominal_floor_mv", s.floor_mv, s.floor_mv) &&
           field(o, "measured_vbus_mv", cJSON_CreateNull()) &&
           field(o, "measured_input_ma", cJSON_CreateNull()) &&
           field(o, "measured_input_mw", cJSON_CreateNull()) &&
#ifndef XH_LOAD_BENCH
           field(o, "local_start", cJSON_CreateFalse()) &&
           field(o, "web_start_ready", cJSON_CreateBool(valid && v->web_start_ready)) &&
           field(o, "min_pct", cJSON_CreateNumber(v->min_pct)) &&
           field(o, "max_pct", cJSON_CreateNumber(v->max_pct)) &&
           number(o, "sample_offer_mw", valid && p->sample_offer_mw, p->sample_offer_mw) &&
           field(o, "sample_source_ready", cJSON_CreateBool(valid && p->sample_source_ready)) &&
           field(o, "pwm_cap_counts", cJSON_CreateNumber(valid ? p->sample_pwm_cap : 0)) &&
           number(o, "input_budget_mw", valid && p->sample_budget_mw, p->sample_budget_mw) &&
           field(o, "led_budget_mw", cJSON_CreateNull()) &&
#else
           field(o, "input_budget_mw", cJSON_CreateNumber(valid ? l->input_mw : 0)) &&
           field(o, "led_budget_mw", cJSON_CreateNumber(valid ? l->led_mw : 0)) &&
#endif
           number(o, "estimated_led_mw", model, p->commanded_mw) &&
           field(o, "scale_ppm", cJSON_CreateNumber(valid ? l->scale_ppm : 0)) &&
           field(o, "reason", cJSON_CreateString(reason)) &&
           field(o, "confidence", cJSON_CreateString(confidence));
}

cJSON *light_response(const light_view_t *v, const char *boot, int64_t now)
{
    const power_report_t *p = &v->output;
    bool fresh = p->feedback_valid && now >= p->updated_ms && now - p->updated_ms < PD_STALE_MS;
    cJSON *root = cJSON_CreateObject();
    // Do not return a partial state on allocation failure.
    if (!root ||
        !field(root, "boot", cJSON_CreateString(boot)) ||
        !field(root, "version", cJSON_CreateNumber(v->version)) ||
        !field(root, "on", cJSON_CreateBool(v->target.on)) ||
        !field(root, "brightness", cJSON_CreateNumber(v->target.brightness_pct)) ||
        !field(root, "cct_k", cJSON_CreateNumber(v->target.cct_k)) ||
        !field(root, "pending", cJSON_CreateBool(v->version != v->applied_version)) ||
        !field(root, "fading", fresh ? cJSON_CreateBool(p->light.fading) : cJSON_CreateNull()) ||
        !output_fields(root, v, fresh) || !supply_fields(root, v, fresh, now)) {
        cJSON_Delete(root);
        return NULL;
    }
    return root;
}
