#include "scan-diag.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "ble-lab.h"
#include "driver/usb_serial_jtag.h"
#include "driver/usb_serial_jtag_vfs.h"
#include "esp_app_desc.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "http_parser.h"
#include "lwip/sockets.h"
#include "xuanhui-hub.h"

#if !defined(CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG) || !defined(CONFIG_LWIP_NETIF_LOOPBACK)
#error "The USB scan lab needs native USB Serial/JTAG and lwIP loopback"
#endif

#define PROTOCOL "XH1 "
enum { TICKET_LEN = 8, MAX_LINE = 32, HTTP_LIMIT = 8192 };
static const char *const TAG = "xh_scan_usb";
static char boot[TICKET_LEN + 1];

bool scan_usb_is_loopback(int fd)
{
    struct sockaddr_storage peer;
    socklen_t len = sizeof(peer);
    // If the peer is unknown, apply the stricter admission rule.
    if (getpeername(fd, (struct sockaddr *)&peer, &len) != 0) return true;
#if CONFIG_LWIP_IPV6
    const struct sockaddr_in6 *addr = (const struct sockaddr_in6 *)&peer;
    return addr->sin6_family == AF_INET6 && IN6_IS_ADDR_LOOPBACK(&addr->sin6_addr);
#else
    const struct sockaddr_in *addr = (const struct sockaddr_in *)&peer;
    return addr->sin_family == AF_INET && addr->sin_addr.s_addr == htonl(INADDR_LOOPBACK);
#endif
}

static bool ready(int fd, bool writing, int64_t deadline)
{
    int64_t left = deadline - esp_timer_get_time();
    if (left <= 0) return false;
    struct timeval timeout = {.tv_sec = left / 1000000, .tv_usec = left % 1000000};
    fd_set fds;
    FD_ZERO(&fds);
    FD_SET(fd, &fds);
    return select(fd + 1, writing ? NULL : &fds, writing ? &fds : NULL, NULL, &timeout) == 1;
}

static int http_complete(http_parser *parser)
{
    *(unsigned *)parser->data = parser->status_code;
    http_parser_pause(parser, 1);
    return 0;
}

static unsigned scan_loopback(void)
{
    // Keep the real HTTP server/task and scan/JSON path. No RF client is added,
    // and neither the destination nor the one GET is controlled by serial input.
#if CONFIG_LWIP_IPV6
    const struct sockaddr_in6 addr = {
        .sin6_family = AF_INET6, .sin6_port = htons(80), .sin6_addr = IN6ADDR_LOOPBACK_INIT,
    };
    static const char req[] = "GET /api/scan HTTP/1.1\r\nHost: [::1]\r\nConnection: close\r\n\r\n";
#else
    const struct sockaddr_in addr = {
        .sin_family = AF_INET, .sin_port = htons(80), .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    static const char req[] = "GET /api/scan HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
#endif
    int fd = socket(((const struct sockaddr *)&addr)->sa_family, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) return 0;
    unsigned status = 0;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) != 0) goto done;
    if (connect(fd, (const struct sockaddr *)&addr, sizeof(addr)) != 0) {
        if (errno != EINPROGRESS || !ready(fd, true, esp_timer_get_time() + 2000000)) goto done;
        int error;
        socklen_t size = sizeof(error);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) != 0 || error) goto done;
    }
    // Never retry a send or a scan after an ambiguous failure.
    if (send(fd, req, sizeof(req) - 1, 0) != sizeof(req) - 1) goto done;
    static const http_parser_settings settings = {.on_message_complete = http_complete};
    http_parser parser = {0};
    http_parser_init(&parser, HTTP_RESPONSE);
    parser.data = &status;
    int64_t deadline = esp_timer_get_time() + 15000000;
    char buf[256];
    size_t total = 0;
    while (ready(fd, false, deadline)) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n < 0 || (total += (size_t)n) > HTTP_LIMIT) break;
        // Drain the entire response, but never copy its SSIDs to USB.
        http_parser_execute(&parser, &settings, buf, n);
        if (status || !n || HTTP_PARSER_ERRNO(&parser) != HPE_OK) break;
    }
done:
    close(fd);
    return status;
}

static void reply(const char *ticket, bool ok, const char *fields)
{
    char line[192];
    int n = snprintf(line, sizeof(line), "\n" PROTOCOL "%.*s {\"ok\":%s,\"boot\":\"%s\"%s}\n",
                     TICKET_LEN, ticket, ok ? "true" : "false", boot, fields);
    // One VFS write shares the USB TX lock with boot/runtime diagnostics.
    if (n > 0 && n < sizeof(line)) (void)write(STDOUT_FILENO, line, n);
}

static void command(const char *line)
{
    if (strncmp(line, PROTOCOL, sizeof(PROTOCOL) - 1) != 0) return;
    const char *ticket = line + sizeof(PROTOCOL) - 1;
    if (strspn(ticket, "0123456789abcdef") != TICKET_LEN || ticket[TICKET_LEN] != ' ') return;
    const char *op = ticket + TICKET_LEN + 1;
    char ssid[XH_SETUP_SSID_SIZE] = "";
    bool setup = network_usb_setup(ssid);
    char fields[136];
    if (!strcmp(op, "status")) {
        wifi_sta_list_t stations;
        int clients = setup && esp_wifi_ap_get_sta_list(&stations) == ESP_OK ? stations.num : -1;
        snprintf(fields, sizeof(fields), ",\"version\":\"%.31s\",\"slot\":\"%.16s\",\"setup\":%s,"
                 "\"ssid\":\"%s\",\"clients\":%d", esp_app_get_description()->version,
                 esp_ota_get_running_partition()->label, setup ? "true" : "false", ssid, clients);
        reply(ticket, true, fields);
    } else if (!setup) {
        reply(ticket, false, ",\"err\":\"not-setup\"");
    } else if (!strcmp(op, "adv-on") || !strcmp(op, "adv-off")) {
        bool on = !strcmp(op, "adv-on");
        esp_err_t err = ble_lab_ab_set_advertising(on);
        if (err == ESP_OK) {
            reply(ticket, true, on ? ",\"adv\":true,\"links\":0" : ",\"adv\":false,\"links\":0");
        } else {
            reply(ticket, false, err == ESP_ERR_TIMEOUT ? ",\"err\":\"ble-timeout\"" : ",\"err\":\"ble-state\"");
        }
    } else if (!strcmp(op, "scan")) {
        unsigned http = scan_loopback();
        snprintf(fields, sizeof(fields), ",\"http\":%u%s", http, http ? "" : ",\"err\":\"loopback\"");
        reply(ticket, http == 200, fields);
    } else {
        reply(ticket, false, ",\"err\":\"bad-command\"");
    }
}

void scan_usb_run(void)
{
    usb_serial_jtag_driver_config_t cfg = {.tx_buffer_size = 1024, .rx_buffer_size = 256};
    esp_err_t err = usb_serial_jtag_driver_install(&cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "USB Serial/JTAG unavailable: %s", esp_err_to_name(err));
        return;
    }
    usb_serial_jtag_vfs_use_driver();
    uint8_t random[TICKET_LEN / 2];
    esp_fill_random(random, sizeof(random));
    hex_encode(random, sizeof(random), boot);
    ESP_LOGI(TAG, "Ready on native USB Serial/JTAG");

    // Reuse the app_main task stack. Drop the entire line on overflow or
    // binary data; an invalid suffix cannot turn into a different command.
    char line[MAX_LINE];
    uint8_t buf[64];
    size_t used = 0;
    bool drop = false;
    for (;;) {
        int n = usb_serial_jtag_read_bytes(buf, sizeof(buf), portMAX_DELAY);
        for (int i = 0; i < n; ++i) {
            uint8_t c = buf[i];
            if (c == '\n') {
                if (!drop && used) {
                    if (line[used - 1] == '\r') --used;
                    line[used] = '\0';
                    command(line);
                }
                used = 0;
                drop = false;
            } else if (used == sizeof(line) - 1 || (used && line[used - 1] == '\r') ||
                       ((c < ' ' || c > '~') && c != '\r')) {
                drop = true;
            } else if (!drop) {
                line[used++] = c;
            }
        }
    }
}
