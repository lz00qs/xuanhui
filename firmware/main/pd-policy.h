#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    PD_CAP_BYTES = 48, PD_MAX_OBJECTS = 7, PD_LIMIT_MA = 3000, PD_GOAL_MW = 30000,
    PD_BC = 1, PD_QC2 = 2, PD_QC3 = 4, PD_ACTIVE = 8, PD_EPR = 16,
    PD_PROTOCOL_MASK = PD_BC | PD_QC2 | PD_QC3 | PD_ACTIVE | PD_EPR,
    PD_POLL_MS = 100, PD_STALE_MS = 800,
};

typedef struct {
    uint8_t address, protocol, current_50ma;
    uint8_t caps[PD_CAP_BYTES];
} pd_sample_t;

typedef enum {
    PDO_ELIGIBLE, PDO_NOT_FIXED, PDO_UNSUPPORTED_VOLTAGE, PDO_OVER_CURRENT,
} pd_filter_t;

typedef struct {
    uint16_t mv, ma;
    pd_filter_t filter;
} pd_pdo_t;

typedef struct {
    pd_pdo_t objects[PD_MAX_OBJECTS];
    uint8_t count, best;  // One-based PDO position. Zero means no eligible object.
    bool outside_spr_guarantee;
} pd_caps_t;

typedef enum {
    PD_STARTING, PD_NO_LINK, PD_UNSUPPORTED, PD_BAD_CAPS, PD_BAD_CURRENT, PD_NO_CHOICE,
    PD_SETTLING, PD_REQUESTING, PD_VERIFYING, PD_UNPROVEN, PD_AMBIGUOUS, PD_INFERRED,
    PD_FALLBACK, PD_OVER_LIMIT, PD_IO_ERROR, PD_WRITE_ERROR, PD_STALE, PD_BOARD_ERROR,
} pd_state_t;

typedef struct {
    pd_state_t state;
    pd_sample_t raw;
    pd_caps_t caps;
    int64_t sampled_ms;
    uint16_t available_ma; // 0x50, not current draw or the RDO
    uint16_t requested_mv; // Last acknowledged 0x0A command in this session
    uint16_t inferred_mv, floor_mv; // Nominal evidence only. Zero means unknown.
    uint8_t attempts;
} pd_status_t;

typedef struct {
    pd_status_t status;
    pd_sample_t previous;
    int64_t stable_since, sent_ms, retry_ms;
    uint8_t previous_id, previous_current, samples;
    bool pause_requests;
} pd_machine_t;

uint32_t pd_crc32(const uint8_t *p, size_t length);
bool pd_decode(const uint8_t *data, size_t length, pd_caps_t *out);
int pd_voltage_code(uint16_t mv);
uint32_t pd_mw(pd_pdo_t pdo);
// A fixed PDO uses 10 mA steps, while register 0x50 reports 50 mA steps.
bool pd_current_matches(uint16_t ma, uint16_t reported);
const char *pd_state_name(pd_state_t state);
const char *pd_filter_name(pd_filter_t reason);

// NULL invalidates the sample immediately. A nonzero return requires one write
// followed by pd_write_result. Time is monotonic milliseconds.
uint16_t pd_step(pd_machine_t *m, const pd_sample_t *sample, int64_t now);
void pd_write_result(pd_machine_t *m, bool ack, int64_t now);
void pd_expire(pd_status_t *status, int64_t now);
