#include "pdm-ledc.h"
#include <stddef.h>
#include "esp_attr.h"
#include "esp_intr_alloc.h"
#include "driver/gpio.h"
#include "freertos/FreeRTOS.h"
#include "soc/gpio_struct.h"
#include "soc/interrupts.h"
#include "soc/ledc_struct.h"

// ESP32-C3, single core. The task masks this level-1 interrupt when
// handing off either channel or taking a snapshot. No IDF driver lock,
// flash access, floating point or allocation in the carrier ISR.
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static pdm_report_t report;
static unsigned phase, consecutive_errors;
static bool staged_pulse;
static uint32_t previous_cycles;

#define XH_CH(i) LEDC.channel_group[0].channel[i]
#define XH_TIMER_COUNT LEDC.timer_group[0].timer[0].value.timer_cnt

// Sample the actual input buffers, independently of the duty registers.
// Ignore edges (including counter rollover) and check only forbidden highs.
static inline __attribute__((always_inline)) bool pads_ok(unsigned w, unsigned c)
{
    const unsigned margin = 16; // ~1 us for pad/clock skew
    unsigned first = XH_TIMER_COUNT;
    unsigned pins = GPIO.in.data;
    unsigned last = XH_TIMER_COUNT;
    if (first < margin || last < first || last + margin >= XH_BOARD_PWM_PERIOD) return true;
    unsigned check = 0;
    if (first > w + margin) check |= 1U << XH_BOARD_WARM_DIM;
    if (last + c + margin < XH_BOARD_PWM_PERIOD) check |= 1U << XH_BOARD_COOL_DIM;
    if (check) ++report.pad_checks;
    if (!(pins & check)) return true;
    ++report.pad_faults;
    report.fault_mask |= pins & check;
    return false;
}

static inline __attribute__((always_inline)) void mute(void)
{
    LEDC.int_ena.lstimer0_ovf = 0;
    XH_CH(0).conf0.sig_out_en = 0;
    XH_CH(1).conf0.sig_out_en = 0;
    XH_CH(0).conf0.low_speed_update = 1;
    XH_CH(1).conf0.low_speed_update = 1;
}

static inline __attribute__((always_inline)) void stage(void)
{
    staged_pulse = pdm_next(&phase, report.plan.density);
    unsigned weak = staged_pulse ? BENCH_MIN_COUNTS : 0;
    unsigned w = report.plan.weak_warm ? weak : report.plan.total - weak;
    unsigned c = report.plan.total - w;
    // Keep the cool falling comparison at count zero even when a pulse
    // is skipped. A fixed nonzero HPOINT + zero duty can lose the falling
    // edge of the previous period. Gate skipped slots to idle-low as well.
    XH_CH(1).hpoint.hpoint = c ? XH_BOARD_PWM_PERIOD - c : 0;
    XH_CH(0).duty.val = w << 4;
    XH_CH(1).duty.val = c << 4;
    XH_CH(0).conf0.sig_out_en = w != 0;
    XH_CH(1).conf0.sig_out_en = c != 0;
    XH_CH(0).conf1.duty_start = 1;
    XH_CH(1).conf1.duty_start = 1;
    XH_CH(0).conf0.low_speed_update = 1;
    XH_CH(1).conf0.low_speed_update = 1;
}

static void IRAM_ATTR overflow(void *arg)
{
    (void)arg;
    LEDC.int_clr.val = 1; // Timer 0 only, write-one-to-clear.
    if (!report.plan.density) return;
    // A delayed interrupt must never split a pair across the next boundary.
    if (XH_TIMER_COUNT >= XH_BOARD_PWM_PERIOD * 3 / 4) {
        ++report.late;
        return;
    }
    unsigned w = XH_CH(0).duty_rd.duty_read >> 4;
    unsigned c = XH_CH(1).duty_rd.duty_read >> 4;
    if (!pads_ok(w, c)) {
        mute();
        return;
    }
    unsigned weak = report.plan.weak_warm ? w : c;
    if (w + c != report.plan.total || weak != (staged_pulse ? BENCH_MIN_COUNTS : 0)) {
        ++report.mismatches;
        if (++consecutive_errors >= 2) {
            mute();
            return; // Latched fault, power task disconnects both DIMs and EN.
        }
    } else {
        consecutive_errors = 0;
        ++report.cycles;
        if (weak) ++report.pulses;
    }
    stage();
}

esp_err_t pdm_ledc_init(void)
{
    pdm_ledc_stop();
    return esp_intr_alloc(ETS_LEDC_INTR_SOURCE, ESP_INTR_FLAG_IRAM | ESP_INTR_FLAG_LEVEL1,
                          overflow, NULL, NULL);
}

void pdm_ledc_stop(void)
{
    portENTER_CRITICAL(&lock);
    LEDC.int_ena.lstimer0_ovf = 0;
    LEDC.int_clr.val = 1;
    report.plan = (pdm_plan_t){0};
    portEXIT_CRITICAL(&lock);
}

void pdm_ledc_start(pdm_plan_t plan)
{
    portENTER_CRITICAL(&lock);
    LEDC.int_ena.lstimer0_ovf = 0;
    if (!report.plan.density || report.plan.weak_warm != plan.weak_warm)
        phase = PDM_SLOTS / 2;
    report.plan = plan;
    previous_cycles = report.cycles;
    consecutive_errors = 0;
    stage();
    LEDC.int_clr.val = 1;
    LEDC.int_ena.lstimer0_ovf = 1;
    portEXIT_CRITICAL(&lock);
}

bool pdm_ledc_read(board_feedback_t *out)
{
    portENTER_CRITICAL(&lock);
    pdm_plan_t plan = report.plan;
    bool ok = true;
    if (plan.density) {
        // Masking an interrupt does not stop the hardware timer. Retry a
        // read straddling a latch instead of reporting a fictitious pair.
        unsigned before;
        do {
            before = XH_TIMER_COUNT;
            out->warm = XH_CH(0).duty_rd.duty_read >> 4;
            out->cool = XH_CH(1).duty_rd.duty_read >> 4;
        } while (XH_TIMER_COUNT < before);
        // HPOINT may already describe the staged slot, DUTY_R is live.
        unsigned staged_c = XH_CH(1).duty.val >> 4;
        ok = LEDC.int_ena.lstimer0_ovf && report.cycles != previous_cycles &&
             pdm_pair(plan, out->warm, out->cool) && !XH_CH(0).hpoint.hpoint &&
             XH_CH(1).hpoint.hpoint == (staged_c ? XH_BOARD_PWM_PERIOD - staged_c : 0);
        previous_cycles = report.cycles;
    } else {
        out->warm = XH_CH(0).duty_rd.duty_read >> 4;
        out->cool = XH_CH(1).duty_rd.duty_read >> 4;
    }
    // The task also samples later phases of the period than the overflow ISR.
    if (ok && !pads_ok(out->warm, out->cool)) {
        mute();
        ok = false;
    }
    out->pdm = report;
    portEXIT_CRITICAL(&lock);
    return ok;
}
