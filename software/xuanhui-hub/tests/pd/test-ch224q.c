#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "ch224q.h"
#include "driver/i2c_master.h"

static int bus, device, probes, resets, removals, reads, writes;
static int address = 0x23, last_protocol = 8, last_current = 60;
static bool timeout, nack;

esp_err_t i2c_new_master_bus(const i2c_master_bus_config_t *cfg, void **out)
{
    assert(cfg->scl_io_num == 8 && cfg->sda_io_num == 3);
    assert(cfg->clk_source == I2C_CLK_SRC_DEFAULT && !bus);
    *out = &bus;
    ++bus;
    return ESP_OK;
}

esp_err_t i2c_master_probe(void *b, uint16_t addr, int ms)
{
    assert(b == &bus && ms == 40 && (addr == 0x22 || addr == 0x23));
    ++probes;
    return addr == address ? ESP_OK : ESP_FAIL;
}

esp_err_t i2c_master_bus_add_device(void *b, const i2c_device_config_t *cfg, void **out)
{
    assert(b == &bus && cfg->device_address == address && cfg->scl_speed_hz == 100000);
    assert(cfg->dev_addr_length == I2C_ADDR_BIT_LEN_7);
    *out = &device;
    return ESP_OK;
}

esp_err_t i2c_master_bus_reset(void *b)
{
    assert(b == &bus);
    ++resets;
    return ESP_OK;
}

esp_err_t i2c_master_bus_rm_device(void *dev)
{
    assert(dev == &device);
    ++removals;
    return ESP_OK;
}

esp_err_t i2c_master_transmit_receive(void *dev, const uint8_t *reg, size_t nr,
                                      uint8_t *dst, size_t len, int ms)
{
    static const uint8_t regs[] = {0x09, 0x50, 0x60, 0x50, 0x09};
    int i = reads % 5;
    assert(dev == &device && nr == 1 && *reg == regs[i] && ms == 40);
    assert(len == (i == 2 ? 48 : 1));
    if (timeout) return ESP_ERR_TIMEOUT;
    ++reads;
    const uint8_t values[] = {0x88, 60, 0xab, last_current, last_protocol};
    memset(dst, values[i], len);
    return ESP_OK;
}

esp_err_t i2c_master_transmit(void *dev, const uint8_t *data, size_t len, int ms)
{
    assert(dev == &device && ms == 40 && len == 2 && data[0] == 0x0a);
    assert(data[1] == writes % 5);
    ++writes;
    return nack ? ESP_FAIL : ESP_OK;
}

int main(void)
{
    pd_sample_t s;
    assert(ch224q_request(5000) == ESP_ERR_INVALID_STATE);
    assert(ch224q_sample(&s) == ESP_OK && probes == 2 && reads == 5);
    assert(s.address == 0x23 && s.protocol == 0x88 && s.current_50ma == 60);
    assert(s.caps[0] == 0xab && s.caps[47] == 0xab);
    last_protocol = 0x80;
    assert(ch224q_sample(&s) == ESP_ERR_INVALID_RESPONSE);
    last_protocol = 8;
    last_current = 40;
    assert(ch224q_sample(&s) == ESP_ERR_INVALID_RESPONSE);
    last_current = 60;
    const uint16_t mv[] = {5000, 9000, 12000, 15000, 20000};
    for (int i = 0; i < 5; ++i) assert(ch224q_request(mv[i]) == ESP_OK);
    assert(ch224q_request(28000) == ESP_ERR_INVALID_ARG);
    assert(ch224q_request(11000) == ESP_ERR_INVALID_ARG && writes == 5);
    timeout = true;
    assert(ch224q_sample(&s) == ESP_ERR_TIMEOUT && resets == 1 && removals == 1);
    timeout = false;
    address = 0x22;
    assert(ch224q_sample(&s) == ESP_OK && probes == 3 && s.address == 0x22);
    nack = true;
    assert(ch224q_request(5000) == ESP_FAIL && resets == 1 && removals == 2);
    assert(ch224q_sample(&s) == ESP_OK && probes == 5);
    puts("PASS I2C pins, probes, reads, torn samples, voltage-only writes, timeout and recovery");
}
