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

static cJSON *number(cJSON *o, const char *name, bool valid, unsigned value)
{
    return valid ? cJSON_AddNumberToObject(o, name, value) : cJSON_AddNullToObject(o, name);
}

static bool output_fields(cJSON *root, const light_view_t *v, bool fresh)
{
    const power_report_t *p = &v->output;
    bool lit = p->feedback.en && (p->feedback.warm || p->feedback.cool);
    cJSON *o = cJSON_AddObjectToObject(root, "output");
    return o && cJSON_AddNumberToObject(o, "applied_version", v->applied_version) &&
           cJSON_AddNumberToObject(o, "sample_ms", p->updated_ms) &&
           cJSON_AddBoolToObject(o, "fixture", v->fixture) &&
           cJSON_AddStringToObject(o, "state", fresh || p->state == POWER_BOARD_FAULT ?
                                   power_state_name(p->state) : "unavailable") &&
           cJSON_AddStringToObject(o, "source", fresh ? "gpio_ledc" : "unknown") &&
           (fresh ? cJSON_AddBoolToObject(o, "en", p->feedback.en) : cJSON_AddNullToObject(o, "en")) &&
           (fresh ? cJSON_AddBoolToObject(o, "active", lit) : cJSON_AddNullToObject(o, "active")) &&
           number(o, "warm_count", fresh, p->feedback.warm) &&
           number(o, "cool_count", fresh, p->feedback.cool) &&
           cJSON_AddNumberToObject(o, "period", POWER_PERIOD) &&
           cJSON_AddNullToObject(o, "measured_brightness");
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
    cJSON *o = cJSON_AddObjectToObject(root, "power");
    return o && cJSON_AddStringToObject(o, "protocol", protocol(&s)) &&
           cJSON_AddStringToObject(o, "pd_state", pd_state_name(s.state)) &&
           number(o, "requested_position", requested, position) &&
           number(o, "requested_mv", s.requested_mv, s.requested_mv) &&
           number(o, "advertised_mw", requested, requested ? pd_mw(*pdo) : 0) &&
           number(o, "available_ma", s.available_ma, s.available_ma) &&
           number(o, "inferred_mv", s.inferred_mv, s.inferred_mv) &&
           number(o, "nominal_floor_mv", s.floor_mv, s.floor_mv) &&
           cJSON_AddNullToObject(o, "measured_vbus_mv") &&
           cJSON_AddNullToObject(o, "measured_input_ma") &&
           cJSON_AddNullToObject(o, "measured_input_mw") &&
#ifndef XH_LOAD_BENCH
           cJSON_AddBoolToObject(o, "local_start", false) &&
           cJSON_AddBoolToObject(o, "web_start_ready", valid && v->web_start_ready) &&
           cJSON_AddNumberToObject(o, "min_pct", v->min_pct) &&
           cJSON_AddNumberToObject(o, "max_pct", v->max_pct) &&
           number(o, "sample_offer_mw", valid && p->sample_offer_mw, p->sample_offer_mw) &&
           cJSON_AddBoolToObject(o, "sample_source_ready", valid && p->sample_source_ready) &&
           cJSON_AddNumberToObject(o, "pwm_cap_counts", valid ? p->sample_pwm_cap : 0) &&
           number(o, "input_budget_mw", valid && p->sample_budget_mw, p->sample_budget_mw) &&
           cJSON_AddNullToObject(o, "led_budget_mw") &&
#else
           cJSON_AddNumberToObject(o, "input_budget_mw", valid ? l->input_mw : 0) &&
           cJSON_AddNumberToObject(o, "led_budget_mw", valid ? l->led_mw : 0) &&
#endif
           number(o, "estimated_led_mw", model, p->commanded_mw) &&
           cJSON_AddNumberToObject(o, "scale_ppm", valid ? l->scale_ppm : 0) &&
           cJSON_AddStringToObject(o, "reason", reason) &&
           cJSON_AddStringToObject(o, "confidence", confidence);
}

cJSON *light_response(const light_view_t *v, const char *boot, int64_t now)
{
    const power_report_t *p = &v->output;
    bool fresh = p->feedback_valid && now >= p->updated_ms && now - p->updated_ms < PD_STALE_MS;
    cJSON *root = cJSON_CreateObject();
    // Do not return a partial state on allocation failure.
    if (!root ||
        !cJSON_AddStringToObject(root, "boot", boot) ||
        !cJSON_AddNumberToObject(root, "version", v->version) ||
        !cJSON_AddBoolToObject(root, "on", v->target.on) ||
        !cJSON_AddNumberToObject(root, "brightness", v->target.brightness_pct) ||
        !cJSON_AddNumberToObject(root, "cct_k", v->target.cct_k) ||
        !cJSON_AddBoolToObject(root, "pending", v->version != v->applied_version) ||
        !(fresh ? cJSON_AddBoolToObject(root, "fading", p->light.fading) :
                  cJSON_AddNullToObject(root, "fading")) ||
        !output_fields(root, v, fresh) || !supply_fields(root, v, fresh, now)) {
        cJSON_Delete(root);
        return NULL;
    }
    return root;
}
