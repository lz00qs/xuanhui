// CH340 App fixture. This translation unit replaces board.c, pdm-ledc.c and
// ch224q.c at link time. No pin setup, I2C transactions or LEDC interrupts.
#include "app-test.h"
#include "ch224q.h"
#include "pdm.h"
#include <stdatomic.h>
#include <string.h>

static const struct {
    const char *name;
    unsigned mv, ma;
} offers[] = {
    {"15", 15000, 3000}, {"20", 20000, 3000}, {"12", 12000, 2500},
    {"9", 9000, 2000}, {"5", 5000, 1000}, {"low", 12000, 1500},
    {"none", 0, 0}, {"io", 0, 0},
    {"over", 15000, 3000}, {"bad", 15000, 3000},
};

// Only the PD task touches the negotiation state. A new offer invalidates
// the old contract even when the voltage and current happen to be equal.
static atomic_uint selected;
static unsigned sampled, message;
static bool negotiated;

const char *app_test_profile(void)
{
    return offers[atomic_load(&selected)].name;
}

bool app_test_select(const char *name)
{
    for (unsigned i = 0; i < sizeof(offers) / sizeof(*offers); ++i) {
        if (!strcmp(offers[i].name, name)) {
            atomic_store(&selected, i);
            return true;
        }
    }
    return false;
}

static void put32(uint8_t *dst, uint32_t v)
{
    for (unsigned i = 0; i < 4; ++i) dst[i] = v >> (8 * i);
}

esp_err_t ch224q_sample(pd_sample_t *out)
{
    unsigned i = atomic_load(&selected);
    if (i != sampled) {
        sampled = i;
        negotiated = false;
        ++message;
    }
    const char *name = offers[i].name;
    if (!strcmp(name, "io")) return ESP_FAIL;
    *out = (pd_sample_t){.address = 0x22};
    unsigned mv = offers[i].mv, ma = offers[i].ma;
    if (!mv) return ESP_OK;
    // Source_Capabilities has a mandatory 5 V object. Give it a distinct
    // current so the real PD policy can identify the negotiated profile.
    unsigned count = mv == 5000 ? 1 : 2;
    out->protocol = PD_ACTIVE;
    out->current_50ma = negotiated ? ma / 50 : 20;
    if (!strcmp(name, "over")) out->current_50ma = 70;
    out->caps[0] = 0x81;
    out->caps[1] = (count << 4) | ((message & 7) << 1) | 1;
    put32(out->caps + 2, (5000 / 50 << 10) | (1000 / 10));
    put32(out->caps + 2 + 4 * (count - 1), (mv / 50 << 10) | (ma / 10));
    size_t end = 2 + count * 4;
    put32(out->caps + end, pd_crc32(out->caps, end));
    if (!strcmp(name, "bad")) out->caps[end] ^= 1;
    return ESP_OK;
}

esp_err_t ch224q_request(uint16_t mv)
{
    if (!mv || sampled != atomic_load(&selected) || mv != offers[sampled].mv)
        return ESP_ERR_INVALID_STATE;
    negotiated = true;
    ++message;
    return ESP_OK;
}

// The control task is the sole writer and reader of the output registers.
// The UART task reads the already published power snapshot instead.
static board_feedback_t reg;
static unsigned phase;
static atomic_bool fail_read;

void app_test_fault(void) { atomic_store(&fail_read, true); }

esp_err_t board_off(void)
{
    reg = (board_feedback_t){0};
    phase = 0;
    return ESP_OK;
}

esp_err_t board_init(void) { return board_off(); }
void board_scan_buttons(int64_t now_us) { (void)now_us; }

esp_err_t board_read_en(bool *high)
{
    if (!high) return ESP_ERR_INVALID_ARG;
    *high = reg.en;
    return ESP_OK;
}

esp_err_t board_release_en(void)
{
    if (reg.en || reg.warm || reg.cool) return ESP_ERR_INVALID_STATE;
    reg.en = true;
    return ESP_OK;
}

static unsigned peak(bool warm)
{
    if (reg.pdm.plan.density) return pdm_peak(reg.pdm.plan, warm);
    return warm ? reg.warm : reg.cool;
}

static bool transition_ok(unsigned warm, unsigned cool)
{
    return reg.en && warm + peak(false) <= BENCH_MAX_TOTAL && cool + peak(true) <= BENCH_MAX_TOTAL;
}

esp_err_t board_set_pwm(uint32_t warm, uint32_t cool)
{
    if (warm > BENCH_MAX_TOTAL || cool > BENCH_MAX_TOTAL || warm + cool > BENCH_MAX_TOTAL ||
        (warm && warm < BENCH_MIN_COUNTS) || (cool && cool < BENCH_MIN_COUNTS))
        return ESP_ERR_INVALID_ARG;
    if ((warm || cool) && !transition_ok(warm, cool)) return ESP_ERR_INVALID_STATE;
    reg = (board_feedback_t){.warm = warm, .cool = cool, .en = reg.en};
    return ESP_OK;
}

esp_err_t board_set_pdm(pdm_plan_t plan)
{
    if (!pdm_valid(plan)) return ESP_ERR_INVALID_ARG;
    if (!transition_ok(pdm_peak(plan, true), pdm_peak(plan, false))) return ESP_ERR_INVALID_STATE;
    reg.pdm.plan = plan;
    return ESP_OK;
}

esp_err_t board_feedback(board_feedback_t *out)
{
    if (!out) return ESP_ERR_INVALID_ARG;
    if (atomic_exchange(&fail_read, false)) return ESP_FAIL;
    pdm_plan_t p = reg.pdm.plan;
    if (p.density) {
        // One representative carrier period per sample, not a timing model.
        bool pulse = pdm_next(&phase, p.density);
        unsigned weak = pulse ? BENCH_MIN_COUNTS : 0;
        reg.warm = p.weak_warm ? weak : p.total - weak;
        reg.cool = p.total - reg.warm;
        ++reg.pdm.cycles;
        reg.pdm.pulses += pulse;
    }
    *out = reg;
    return ESP_OK;
}
