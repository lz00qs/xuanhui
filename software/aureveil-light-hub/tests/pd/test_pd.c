#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "pd_policy.h"

// https://kyrosengineering.com/tools/usb-pd/ example payload, followed by
// independently computed little-endian zlib.crc32 (90 fb b1 19).
static const char *example = "a1612c9101082cd102002cc103002cb10400454106003c21dcc090fbb119";
// 2026-12-11, Hub at 0x22 on the multi-profile PD charger. Meter read 20 V.
static const char *charger = "a1672c9181082cd102002cb104002c4106003c32dcc03c2da4c157bcf47e"
                             "000000000000000000000000000000000000";
// Synthetic SPR frames, encoded separately from the decoder.
static const char *strong = "a1512c9101002cd102002cc103002cb10400f441060085af7403";
static const char *equal = "a1312c910100c8b0040096400600f82d609e";
static const char *weak = "a1312c9101002cd10200c8c003007b35f2d5";
static const char *w24 = "a1212c910100c8c003002745db15";
static const char *amb = "a1312c9101002cd102002cb10400b4779d96";
static const char *amb_next = "a1332c9101002cd102002cb10400ffc2c1f6";

static pd_sample_t frame(const char *hex, uint8_t current)
{
    pd_sample_t s = {.address = 0x22, .protocol = PD_ACTIVE, .current_50ma = current};
    assert(strlen(hex) % 2 == 0 && strlen(hex) <= 2 * PD_CAP_BYTES);
    for (size_t i = 0; hex[2 * i]; ++i) assert(sscanf(hex + 2*i, "%2hhx", &s.caps[i]) == 1);
    return s;
}

static pd_caps_t choose(const char *hex, int position, unsigned mv, unsigned mw)
{
    pd_sample_t s = frame(hex, 60);
    pd_caps_t caps;
    assert(pd_decode(s.caps, sizeof(s.caps), &caps));
    assert(caps.best == position);
    if (position) {
        pd_pdo_t best = caps.objects[position - 1];
        assert(best.mv == mv && pd_mw(best) == mw && best.ma <= 3000);
    }
    return caps;
}

static void decoding(void)
{
    pd_caps_t caps = choose(example, 4, 15000, 45000);
    assert(caps.count == 6 && caps.objects[4].ma == 3250);
    assert(caps.objects[4].filter == PDO_OVER_CURRENT && caps.objects[5].filter == PDO_NOT_FIXED);
    assert(strlen(charger) == 2 * PD_CAP_BYTES);
    caps = choose(charger, 4, 20000, 60000);
    assert(caps.count == 6 && caps.objects[0].mv == 5000 && caps.objects[1].mv == 9000);
    assert(caps.objects[2].mv == 15000 && caps.objects[3].mv == 20000);
    for (int i = 0; i < 4; ++i)
        assert(caps.objects[i].ma == 3000 && caps.objects[i].filter == PDO_ELIGIBLE);
    assert(caps.objects[4].filter == PDO_NOT_FIXED && caps.objects[5].filter == PDO_NOT_FIXED);
    caps = choose(strong, 4, 15000, 45000);
    assert(caps.objects[4].ma == 5000 && caps.outside_spr_guarantee);
    caps = choose(equal, 3, 20000, PD_GOAL_MW);
    assert(pd_mw(caps.objects[1]) == PD_GOAL_MW);
    choose(weak, 2, 9000, 27000);
    choose(w24, 2, 12000, 24000);
    choose("a1212c9101002cd102004e6b3948", 2, 9000, 27000);
    choose("a121f4910100f441060065ea5ee7", 0, 0, 0);
    caps = choose("a1212c9101002c210300df29e6e4", 1, 5000, 15000);
    assert(caps.objects[1].filter == PDO_UNSUPPORTED_VOLTAGE);
    caps = choose("a1412c91010001900140019001803c21dcc08f972920", 1, 5000, 15000);
    for (int i = 1; i < 4; ++i) assert(caps.objects[i].filter == PDO_NOT_FIXED);
    const int voltages[] = {5000, 9000, 12000, 15000, 20000};
    for (int i = 0; i < 5; ++i) assert(pd_voltage_code(voltages[i]) == i);
    assert(pd_voltage_code(28000) < 0 && pd_voltage_code(0) < 0 && pd_voltage_code(11000) < 0);
    puts("PASS source frame, ratings, 3 A rejection, sorting, fixed-only commands");

    pd_sample_t s = frame(example, 60);
    for (size_t len = 0; len < strlen(example) / 2; ++len) assert(!pd_decode(s.caps, len, &caps));
    for (unsigned bit = 0; bit < 30 * 8; ++bit) {
        s.caps[bit/8] ^= 1U << (bit%8);
        assert(!pd_decode(s.caps, sizeof(s.caps), &caps));
        s.caps[bit/8] ^= 1U << (bit%8);
    }
    // Public CH224Q example prefix. Header advertises six PDOs, one is not enough.
    // https://aiot.csdn.net/69df63d20a2f6a37c5a023e7.html section VI
    const char *bad[] = {"", "a1612c91810a", "a1112cd10200d9f09b6a",
        "a1212c9101002c9101004db58e13", "a1212c91010000d00200ff111fa3",
        "a1113c21dcc0b7fe990b", "a1212c91010096c008007de4fddd",
        "a1312c9101002cb10400c8d00200b208208d", "a1212c910100f5b10400fbf1e80d"};
    for (size_t i = 0; i < sizeof(bad)/sizeof(*bad); ++i) {
        s = frame(bad[i], 60);
        assert(!pd_decode(s.caps, sizeof(s.caps), &caps) && !caps.best);
    }
    s = frame(w24, 40);
    memset(s.caps + 14, 0xff, 34); // stale tail beyond NDO and CRC
    assert(pd_decode(s.caps, 48, &caps) && caps.count == 2 && caps.best == 2);
    puts("PASS short, corrupted, empty, duplicated, unordered, malformed and stale data");
}

static void request(pd_machine_t *m, pd_sample_t *s, int mv)
{
    *m = (pd_machine_t){0};
    assert(!pd_step(m, s, 0) && !pd_step(m, s, 100));
    assert(pd_step(m, s, 200) == mv && !m->status.floor_mv);
    pd_write_result(m, true, 200);
    assert(m->status.requested_mv == mv && !m->status.inferred_mv);
}

static void observe(pd_machine_t *m, pd_sample_t *s, int from, int to)
{
    for (int t = from; t <= to; t += 100) assert(!pd_step(m, s, t));
}

static void sessions(void)
{
    pd_machine_t m;
    // Hub 2026-12-11, USB-C on Mac, 0x22. Complete 0x60..0x8f capture.
    pd_sample_t s = frame("a11f2c91012fe2adcd250000000000000000000000000000"
                          "000000000000000000000000000000000000000000000000", 0x3c);
    s.protocol = 0x88;
    request(&m, &s, 5000);
    assert(m.status.caps.count == 1 && m.status.available_ma == 3000);
    assert(pd_mw(m.status.caps.objects[0]) == 15000);
    for (int t = 300; t <= 2400; t += 100) {
        s.protocol ^= 0x80;
        assert(!pd_step(&m, &s, t) && !m.status.floor_mv);
    }
    assert(m.status.state == PD_UNPROVEN);
    s.protocol = 0x80;
    assert(!pd_step(&m, &s, 2500) && m.status.state == PD_NO_LINK && !m.status.available_ma);
    s.protocol = PD_ACTIVE;
    s.current_50ma = 0xff;
    assert(!pd_step(&m, &s, 2600) && m.status.state == PD_BAD_CURRENT && !m.status.available_ma);
    puts("PASS live Hub 0x88 / 0x3c, reserved bits, single 5 V 3 A PDO and invalid current");

    // This charger reports the same 0x50 at 20 V and on a request for 9 V.
    // A fresh Source_Capabilities message still cannot prove which one is active.
    s = frame(charger, 60);
    s.protocol = 0x88;
    request(&m, &s, 20000);
    s = frame("a1632c9181082cd102002cb104002c4106003c32dcc03c2da4c1acf64985", 60);
    s.protocol = 0x88;
    observe(&m, &s, 300, 2500);
    assert(m.status.state == PD_AMBIGUOUS && !m.status.inferred_mv);
    assert(m.status.floor_mv == 5000 && m.status.caps.best == 4);
    puts("PASS multi-profile Hub charger: four 3 A PDOs, no 12 V, fresh message, 5 V floor");

    s = frame(equal, 60);
    request(&m, &s, 20000);
    s.current_50ma = 30;
    observe(&m, &s, 300, 500);
    assert(!m.status.floor_mv);
    observe(&m, &s, 600, 1900);
    assert(m.status.state == PD_INFERRED && m.status.inferred_mv == 20000);
    pd_status_t snapshot = m.status;
    pd_expire(&snapshot, 2700);
    assert(snapshot.state == PD_STALE && !snapshot.floor_mv && !snapshot.available_ma);
    pd_machine_t lost = m;
    assert(!pd_step(&lost, &s, 2700));
    assert(lost.status.state == PD_SETTLING && !lost.status.requested_mv && !lost.status.floor_mv);
    lost = m;
    pd_sample_t bad = s;
    bad.caps[2] ^= 1;
    assert(!pd_step(&lost, &bad, 2000) && lost.status.state == PD_BAD_CAPS);
    assert(!lost.status.floor_mv && !lost.status.caps.count && !lost.status.requested_mv);
    bad = frame("a121f4910100f441060065ea5ee7", 100);
    observe(&lost, &bad, 2100, 6000);
    assert(lost.status.state == PD_NO_CHOICE && !lost.status.floor_mv);
    bad.protocol = PD_BC;
    observe(&lost, &bad, 6100, 7500);
    assert(lost.status.state == PD_NO_LINK && !lost.status.caps.count && !lost.status.available_ma);
    puts("PASS expired, corrupt, all-over-limit and USB-only samples revoke previous evidence");
    s = frame(weak, 40); // shared charger offers less power
    assert(!pd_step(&m, &s, 2000) && !m.status.floor_mv && !m.status.requested_mv);
    assert(!pd_step(&m, &s, 2100) && pd_step(&m, &s, 2200) == 9000);
    pd_write_result(&m, true, 2200);
    s.current_50ma = 60;
    observe(&m, &s, 2300, 2800);
    assert(m.status.state == PD_AMBIGUOUS && !m.status.inferred_mv && m.status.floor_mv == 5000);
    assert(!pd_step(&m, NULL, 2900) && m.status.state == PD_IO_ERROR && !m.status.floor_mv);
    s.protocol = 0; // stale table + stale reg50 after unplug
    observe(&m, &s, 3000, 4300);
    assert(m.status.state == PD_NO_LINK && !m.status.caps.count && !m.status.available_ma);
    s.protocol = PD_ACTIVE | PD_EPR;
    assert(!pd_step(&m, &s, 4400) && m.status.state == PD_UNSUPPORTED);
    s.protocol = PD_ACTIVE;
    s.address = 0x23;
    observe(&m, &s, 4500, 4600);
    assert(pd_step(&m, &s, 4700) == 9000);
    puts("PASS new current, expiry, downgrade, I2C loss, unplug, EPR rejection and reattach");

    s = frame(amb, 60);
    request(&m, &s, 15000);
    s.protocol = 0;
    assert(!pd_step(&m, &s, 300));
    s.protocol = PD_ACTIVE;
    observe(&m, &s, 400, 3000);
    assert(m.status.state == PD_UNPROVEN && !m.status.floor_mv && m.status.attempts == 1);
    s = frame(amb_next, 60);
    observe(&m, &s, 3100, 3500);
    assert(m.status.state == PD_AMBIGUOUS && m.status.floor_mv == 5000);
    s.current_50ma = 100;
    assert(!pd_step(&m, &s, 3600) && !m.status.floor_mv && m.status.state == PD_OVER_LIMIT);
    assert(!pd_step(&m, &s, 3700) && pd_step(&m, &s, 3800) == 15000);
    s = frame(strong, 100);
    request(&m, &s, 15000);
    s.current_50ma = 60;
    observe(&m, &s, 300, 2500);
    assert(m.status.state == PD_UNPROVEN && !m.status.floor_mv);
    puts("PASS old PD bit, repeated handshake, ambiguous current, >3 A recovery, 100 W uncertainty");

    for (int units = 46; units <= 47; ++units) {
        s = frame("a1212c910100e9b00400eb73e516", 60); // 15 V / 2330 mA
        request(&m, &s, 15000);
        s.current_50ma = units;
        observe(&m, &s, 300, 7500);
        assert(m.status.state == PD_UNPROVEN && !m.status.floor_mv && m.status.attempts == 1);
    }
    puts("PASS coarse 0x50 reading cannot prove a 2330 mA profile or trigger a retry loop");

    for (int ack = 0; ack < 2; ++ack) {
        s = frame(w24, 60);
        m = (pd_machine_t){0};
        int writes = 0;
        for (int t = 0; t < 20000; t += 100) {
            uint16_t mv = pd_step(&m, &s, t);
            if (mv) {
                assert(mv == 12000 && (t == 200 || t == 2200 || t == 6200));
                pd_write_result(&m, ack, t);
                ++writes;
            }
            assert(!m.status.floor_mv);
        }
        assert(writes == 3 && m.status.state == (ack ? PD_FALLBACK : PD_WRITE_ERROR));
    }
    puts("PASS NACK, rejected request, fallback and bounded retries");
}

int main(void)
{
    decoding();
    sessions();
    pd_sample_t sample = frame("a1212c9101002cc103007ff9044d", 60);
    pd_machine_t machine = {.pause_requests = true};
    for (int t = 100; t <= 1000; t += 100) assert(!pd_step(&machine, &sample, t));
    assert(!machine.status.attempts);
    assert(!pd_step(&machine, NULL, 1100) && machine.status.state == PD_IO_ERROR);
    machine.pause_requests = false;
    assert(!pd_step(&machine, &sample, 1200) && !pd_step(&machine, &sample, 1300));
    assert(pd_step(&machine, &sample, 1400) == 12000 && machine.status.attempts == 1);
    puts("PASS OTA pauses requests without stopping sampling or spending retries");
    return 0;
}
