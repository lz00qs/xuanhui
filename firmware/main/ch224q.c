#include "ch224q.h"
#include "board.h"
#include "driver/i2c_master.h"

enum { REG_PROTOCOL = 0x09, REG_VOLTAGE = 0x0a, REG_CURRENT = 0x50, REG_CAPS = 0x60,
       TIMEOUT_MS = 40 };

static i2c_master_bus_handle_t bus;
static i2c_master_dev_handle_t device;
static uint8_t address = 0x22;

static esp_err_t connect(void)
{
    if (device) return ESP_OK;
    if (!bus) {
        const i2c_master_bus_config_t config = {
            .i2c_port = -1, .sda_io_num = XH_BOARD_PD_SDA, .scl_io_num = XH_BOARD_PD_SCL,
            .clk_source = I2C_CLK_SRC_DEFAULT, .glitch_ignore_cnt = 7,
            // External R7/R8. Leave internal pull-ups disabled.
        };
        esp_err_t err = i2c_new_master_bus(&config, &bus);
        if (err != ESP_OK) return err;
    }
    esp_err_t err = i2c_master_probe(bus, address, TIMEOUT_MS);
    if (err != ESP_OK) {
        address ^= 1; // 7-bit 0x22 / 0x23, without the R/W bit
        err = i2c_master_probe(bus, address, TIMEOUT_MS);
        if (err != ESP_OK) return err;
    }
    const i2c_device_config_t config = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7, .device_address = address, .scl_speed_hz = 100000,
    };
    return i2c_master_bus_add_device(bus, &config, &device);
}

static esp_err_t transfer_failed(esp_err_t err)
{
    if (err == ESP_ERR_TIMEOUT && bus) i2c_master_bus_reset(bus);
    if (device && i2c_master_bus_rm_device(device) == ESP_OK) {
        device = NULL;
        address ^= 1;
    }
    return err;
}

static esp_err_t read_reg(uint8_t reg, uint8_t *bytes, size_t count)
{
    return i2c_master_transmit_receive(device, &reg, 1, bytes, count, TIMEOUT_MS);
}

esp_err_t ch224q_sample(pd_sample_t *sample)
{
    esp_err_t err = connect();
    if (err != ESP_OK) return transfer_failed(err);
    pd_sample_t s = {.address = address};
    uint8_t protocol, current;
    err = read_reg(REG_PROTOCOL, &s.protocol, 1);
    if (err == ESP_OK) err = read_reg(REG_CURRENT, &s.current_50ma, 1);
    if (err == ESP_OK) err = read_reg(REG_CAPS, s.caps, sizeof(s.caps));
    if (err == ESP_OK) err = read_reg(REG_CURRENT, &current, 1);
    if (err == ESP_OK) err = read_reg(REG_PROTOCOL, &protocol, 1);
    if (err != ESP_OK) return transfer_failed(err);
    // Never combine pre- and post-renegotiation values into one observation.
    if (((protocol ^ s.protocol) & PD_PROTOCOL_MASK) ||
        ((protocol & PD_ACTIVE) && current != s.current_50ma))
        return ESP_ERR_INVALID_RESPONSE;
    *sample = s;
    return ESP_OK;
}

esp_err_t ch224q_request(uint16_t mv)
{
    int code = pd_voltage_code(mv);
    if (code < 0) return ESP_ERR_INVALID_ARG;
    if (!device) return ESP_ERR_INVALID_STATE;
    const uint8_t command[] = {REG_VOLTAGE, (uint8_t)code};
    esp_err_t err = i2c_master_transmit(device, command, sizeof(command), TIMEOUT_MS);
    return err == ESP_OK ? ESP_OK : transfer_failed(err);
}
