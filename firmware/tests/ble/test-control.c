// Replay GAP sequences against the callbacks registered by the production service.
#include <stdio.h>
#include "fakes/host.h"
#include "freertos/semphr.h"

static const char phone_id[] = "0-00ab04030201", mac_id[] = "1-03ab04030201";

static xh_ble_status_t status(void)
{
    xh_ble_status_t s;
    xh_ble_status(&s);
    return s;
}

static int access_chr(unsigned h, unsigned id, unsigned op, struct os_mbuf *mbuf)
{
    const unsigned handles[] = {[CONTROL] = STATE_HANDLE - 2, [STATE] = STATE_HANDLE,
                                [OTA_CONTROL] = STATE_HANDLE + 3, [OTA_DATA] = STATE_HANDLE + 5,
                                [APP_VERSION] = STATE_HANDLE + 7, [MANAGEMENT] = STATE_HANDLE + 9,
                                [PAIRING] = STATE_HANDLE + 11};
    const struct ble_gatt_chr_def *c = characteristic[id];
    struct ble_gatt_access_ctxt ctx = {.op = op, .om = mbuf, .chr = c};
    return c->access_cb(h, handles[id], &ctx, c->arg);
}

static int read_state(unsigned h)
{
    return access_chr(h, STATE, BLE_GATT_ACCESS_OP_READ_CHR, &packet);
}

static int read_control(unsigned h)
{
    packet.om_len = 0;
    int rc = access_chr(h, CONTROL, BLE_GATT_ACCESS_OP_READ_CHR, &packet);
    if (rc) assert(!packet.om_len);
    else {
        uint8_t expected[XH_BLE_STATE_BYTES];
        xh_ble_encode(expected, light.target, light.version);
        assert(packet.om_len == sizeof(expected) && !memcmp(data, expected, sizeof(expected)));
    }
    return rc;
}

static int read_version(unsigned h)
{
    uint8_t bytes[sizeof(app.version)] = {0};
    struct os_mbuf response = {.om_data = bytes};
    int rc = access_chr(h, APP_VERSION, BLE_GATT_ACCESS_OP_READ_CHR, &response);
    if (rc) assert(!response.om_len);
    else {
        assert(response.om_len == strlen(app.version));
        assert(!memcmp(bytes, app.version, response.om_len));
    }
    return rc;
}

static int read_ota(unsigned h)
{
    uint8_t bytes[XH_OTA_STATUS_SIZE] = {0};
    struct os_mbuf response = {.om_data = bytes};
    int rc = access_chr(h, OTA_CONTROL, BLE_GATT_ACCESS_OP_READ_CHR, &response);
    if (rc) assert(!response.om_len);
    else {
        assert(response.om_len == sizeof(bytes));
        for (unsigned i = 0; i < sizeof(bytes); ++i) assert(bytes[i] == i + 1);
    }
    return rc;
}

static int write_chr(unsigned h, unsigned id, uint8_t *bytes, unsigned len)
{
    struct { struct os_mbuf m; struct os_mbuf_pkthdr hdr; } cmd =
        {.m.om_data = bytes, .hdr.omp_len = len};
    return access_chr(h, id, BLE_GATT_ACCESS_OP_WRITE_CHR, &cmd.m);
}

static int write_target(unsigned h, uint8_t on, uint8_t brightness)
{
    uint8_t patch[] = {on, brightness, 0, 0};
    return write_chr(h, CONTROL, patch, sizeof(patch));
}

static int send_fragment(unsigned h, uint16_t id, uint16_t offset, uint16_t length, const char *fragment)
{
    uint16_t header[] = {id, offset, length};
    uint8_t buf[244];
    size_t n = strlen(fragment);
    assert(sizeof(header) + n <= sizeof(buf));
    memcpy(buf, header, sizeof(header));
    memcpy(buf + sizeof(header), fragment, n);
    return write_chr(h, MANAGEMENT, buf, sizeof(header) + n);
}

static int read_fragment(unsigned h)
{
    struct os_mbuf response = {.om_data = management_response};
    int rc = access_chr(h, MANAGEMENT, BLE_GATT_ACCESS_OP_READ_CHR, &response);
    if (rc) assert(!response.om_len);
    return rc ? -rc : response.om_len;
}

static void complete_job(unsigned code, const char *text)
{
    assert(pending);
    pending->code = code;
    pending->reply = malloc(strlen(text) + 1);
    assert(pending->reply);
    strcpy(pending->reply, text);
    atomic_store(&pending->done, true);
    management_release(pending); // HTTPD's reference
    pending = NULL;
}

static void check_reply(unsigned h, uint16_t id, uint16_t code, const char *text)
{
    size_t length = strlen(text);
    size_t limit = h == PHONE ? 13 : 232;
    for (size_t offset = 0; offset < length; offset += limit) {
        uint16_t header[] = {id, code, offset, length};
        size_t n = length - offset < limit ? length - offset : limit;
        assert(read_fragment(h) == (int)(sizeof(header) + n));
        assert(!memcmp(management_response, header, sizeof(header)));
        assert(!memcmp(management_response + sizeof(header), text + offset, n));
    }
    assert(read_fragment(h) == -BLE_ATT_ERR_UNLIKELY);
}

static void management_denied(unsigned h)
{
    assert(read_fragment(h) == -BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(send_fragment(h, 1, 0, 2, "{}") == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
}

static void test_management(void)
{
    assert(status().authenticated == 2);
    assert(send_fragment(PHONE, 0, 0, 2, "{}") == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    assert(send_fragment(PHONE, 1, 0, 1, "") == BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN);
    assert(send_fragment(PHONE, 1, 0, XH_MANAGEMENT_LIMIT + 1, "{}") == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    assert(send_fragment(PHONE, 1, 1, 2, "{}") == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    const char query[] = "{\"endpoint\":\"status\"}";
    const unsigned total = sizeof(query) - 1;
    assert(!send_fragment(PHONE, 0x1234, 0, total, "{\"endpoint\":"));
    assert(!pending && send_fragment(PHONE, 4, 12, total, query + 12) == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    assert(send_fragment(PHONE, 0x1234, 11, total, query + 11) == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    assert(!send_fragment(PHONE, 0x1234, 12, total, query + 12));
    assert(pending && !strcmp(pending->request, query) && atomic_load(&pending->refs) == 2);
    assert(!strcmp(pending->peer_id, phone_id));
    assert(send_fragment(PHONE, 2, 0, 2, "{}") == 0x81);
    uint16_t waiting[] = {0x1234, 0, 0, 0};
    assert(read_fragment(PHONE) == sizeof(waiting) && !memcmp(management_response, waiting, sizeof(waiting)));
    assert(read_fragment(MAC) == -BLE_ATT_ERR_UNLIKELY);
    const char error[] = "请先登录管理员";
    complete_job(401, error);
    // Matching request IDs and a client-supplied address must not select
    // another link's identity or expose its reply.
    const char spoof[] = "{\"endpoint\":\"status\",\"ble_peer_id\":\"0-00ab04030201\"}";
    assert(!send_fragment(MAC, 0x1234, 0, sizeof(spoof) - 1, spoof));
    assert(!strcmp(pending->peer_id, mac_id));
    char large[260];
    memset(large, 'x', sizeof(large) - 1);
    large[sizeof(large) - 1] = 0;
    complete_job(200, large);
    check_reply(PHONE, 0x1234, 401, error);
    check_reply(MAC, 0x1234, 200, large);

    reject_job = true;
    assert(send_fragment(MAC, 3, 0, 2, "{}") == BLE_ATT_ERR_INSUFFICIENT_RES);
    reject_job = false;
    assert(read_fragment(MAC) == -BLE_ATT_ERR_UNLIKELY);
    assert(!send_fragment(PHONE, 3, 0, 2, "{}"));
    now += 15000000;
    poll(NULL);
    assert(atomic_load(&pending->refs) == 1 && read_fragment(PHONE) == -BLE_ATT_ERR_UNLIKELY);
    complete_job(200, "{}"); // Late HTTPD completion after the link dropped its reference.
    enabled = false;
    management_denied(MAC);
    assert(read_control(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    enabled = true;
    puts("PASS BLE management authentication, fragmentation, isolation, backpressure and expiry");
}

static uint8_t manifest[XH_OTA_MANIFEST_SIZE] = {1, 2, 3, [XH_OTA_MANIFEST_SIZE - 1] = 0xa5};

static void ota_denied(unsigned h)
{
    unsigned reads = ota.reads, writes = ota.writes;
    assert(read_ota(h) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(write_chr(h, OTA_CONTROL, manifest, sizeof(manifest)) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(write_chr(h, OTA_DATA, manifest, sizeof(manifest)) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(ota.reads == reads && ota.writes == writes);
}

#define GAP(kind, ...) gap(&(struct ble_gap_event){.type = BLE_GAP_EVENT_##kind, __VA_ARGS__}, NULL)

static uint8_t pairing_state(unsigned h)
{
    uint8_t byte;
    struct os_mbuf response = {.om_data = &byte};
    assert(!access_chr(h, PAIRING, BLE_GATT_ACCESS_OP_READ_CHR, &response));
    assert(response.om_len == 1);
    return byte;
}

static int request_pairing(unsigned h)
{
    uint8_t request = 1;
    return write_chr(h, PAIRING, &request, 1);
}

static void pairing_unavailable(unsigned h)
{
    uint8_t byte;
    struct os_mbuf response = {.om_data = &byte};
    assert(access_chr(h, PAIRING, BLE_GATT_ACCESS_OP_READ_CHR, &response) == 0x85);
    assert(!response.om_len && request_pairing(h) == 0x85 && !ticket);
}

static void open_window(void)
{
    assert(!ticket);
    until = now + 180000000;
    decision = 0;
    poll(NULL);
    assert(status().remaining_s == 180 && ble_hs_cfg.sm_sec_lvl == 1);
}

static void connect_peer(unsigned h)
{
    assert(broadcasting);
    broadcasting = false;
    unsigned before = central[h].requests;
    GAP(CONNECT, .connect.conn_handle = h);
    if (central[h].peer.ltk_present) {
        assert(pairing_state(h) == 6 && central[h].requests == before + 1);
        assert(request_pairing(h) == 0x85);
    } else assert(central[h].requests == before);
    assert(read_control(h) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_state(h) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_version(h) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    management_denied(h);
    ota_denied(h);
}

static void disconnect_peer(unsigned h)
{
    GAP(DISCONNECT, .disconnect.conn.conn_handle = h);
    central[h].security = (struct ble_gap_sec_state){0};
}

static void encrypt(unsigned h)
{
    central[h].security = (struct ble_gap_sec_state){
        .encrypted = true, .authenticated = central[h].our.authenticated, .bonded = true, .key_size = 16};
    GAP(ENC_CHANGE, .enc_change.conn_handle = h);
}

static void subscribe(unsigned h)
{
    GAP(SUBSCRIBE, .subscribe = {.conn_handle = h, .attr_handle = STATE_HANDLE, .cur_notify = 1});
}

static void unsubscribe(unsigned h)
{
    GAP(SUBSCRIBE, .subscribe = {.conn_handle = h, .attr_handle = STATE_HANDLE, .prev_notify = 1});
}

static void request_and_wait(unsigned h)
{
    open_window();
    connect_peer(h);
    assert(pairing_state(h) == 1 && !ticket);
    assert(!request_pairing(h) && ticket);
    assert(pairing_state(h) == 2 && !broadcasting);
    assert(!request_pairing(h) && ble_hs_cfg.sm_sec_lvl == 1);
    assert(read_control(h) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
}

static void approve(unsigned h)
{
    unsigned before = central[h].requests;
    decision = 1;
    poll(NULL);
    assert(ble_hs_cfg.sm_sec_lvl == 2 && central[h].requests == before + 1);
    assert(pairing_state(h) == 3 && !status().remaining_s && !broadcasting);
    assert(write_target(h, 255, 45) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
}

static void begin_pair(unsigned h)
{
    request_and_wait(h);
    approve(h);
}

static int save_bond(unsigned h, int type)
{
    union ble_store_value v = {.sec = {
        .peer_addr = address(h), .key_size = 16, .ltk_present = 1, .sc = 1}};
    return ble_hs_cfg.store_write_cb(type, &v);
}

static void complete_pair(unsigned h)
{
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = h);
    for (int i = 0; i < 2; ++i) {
        int type = i ? BLE_STORE_OBJ_TYPE_PEER_SEC : BLE_STORE_OBJ_TYPE_OUR_SEC;
        int rc = save_bond(h, type);
        if (i && (fail_write == BLE_STORE_OBJ_TYPE_OUR_SEC || fail_write == FAIL_BOTH))
            assert(rc == BLE_HS_EAUTHEN);
        else assert(rc == ((fail_write == type || fail_write == FAIL_BOTH) ? BLE_HS_ESTORE_FAIL : 0));
    }
    encrypt(h);
    assert(!status().remaining_s && !ticket && ble_hs_cfg.sm_sec_lvl == 1);
    assert(accepted == !fail_write);
    if (accepted) assert(pairing_state(h) == 4 && request_pairing(h) == 0x85);
}

static void test_window_and_storage(void)
{
    assert(status().available && !broadcasting);
    open_window();
    connect_peer(PHONE);
    connect_peer(MAC);
    uint8_t wrong[] = {2, 1};
    assert(write_chr(PHONE, PAIRING, wrong, 2) == BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN);
    assert(write_chr(PHONE, PAIRING, wrong, 1) == BLE_ATT_ERR_VALUE_NOT_ALLOWED);
    assert(!ticket && !request_pairing(PHONE) && pairing_state(PHONE) == 2);
    assert(pairing_state(MAC) == 5 && request_pairing(MAC) == 0x85);
    assert(ble_hs_cfg.sm_sec_lvl == 1 && !central[PHONE].requests && !central[MAC].requests);
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = PHONE);
    assert(save_bond(PHONE, BLE_STORE_OBJ_TYPE_OUR_SEC) == BLE_HS_EAUTHEN);
    disconnect_peer(PHONE);
    assert(!ticket && finished == 1 && !accepted);
    assert(pairing_state(MAC) == 0 && request_pairing(MAC) == 0x85);
    disconnect_peer(MAC);
    request_and_wait(PHONE);
    decision = -1;
    poll(NULL);
    assert(!accepted && !ticket && finished == 2 && !central[PHONE].requests);
    disconnect_peer(PHONE);
    request_and_wait(PHONE);
    now += 179000000;
    approve(PHONE);
    now += 1000000;
    poll(NULL);
    assert(!accepted && !ticket && finished == 3 && ble_hs_cfg.sm_sec_lvl == 1);
    disconnect_peer(PHONE);
    begin_pair(PHONE);
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = MAC);
    assert(save_bond(MAC, BLE_STORE_OBJ_TYPE_OUR_SEC) == BLE_HS_EAUTHEN);
    network_pair_cancel();
    poll(NULL);
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = PHONE);
    assert(save_bond(PHONE, BLE_STORE_OBJ_TYPE_OUR_SEC) == BLE_HS_EAUTHEN);
    assert(!status().remaining_s && !broadcasting && central[PHONE].closes);
    disconnect_peer(PHONE);

    begin_pair(PHONE);
    now += 30000000;
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = PHONE);
    assert(save_bond(PHONE, BLE_STORE_OBJ_TYPE_OUR_SEC) == BLE_HS_EAUTHEN);
    poll(NULL);
    assert(!status().remaining_s && !broadcasting);
    disconnect_peer(PHONE);

    const int failures[] = {BLE_STORE_OBJ_TYPE_OUR_SEC, BLE_STORE_OBJ_TYPE_PEER_SEC, FAIL_BOTH};
    for (unsigned i = 0; i < sizeof(failures) / sizeof(*failures); ++i) {
        fail_write = failures[i];
        begin_pair(PHONE);
        complete_pair(PHONE);
        assert(read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
        assert(!status().bonds && !central[PHONE].our.ltk_present && !central[PHONE].peer.ltk_present);
        disconnect_peer(PHONE);
    }
    fail_write = 0;
    puts("PASS BLE SW2 first request, denial, disconnect, 180/30 s limits, persistence rollback");
}

static void test_pair_isolation(void)
{
    open_window();
    broadcasting = false;
    assert(pairing_state(PHONE) == 1 && !request_pairing(PHONE));
    uint32_t original = ticket;
    GAP(CONNECT, .connect.conn_handle = PHONE);
    assert(ticket == original && pairing_state(PHONE) == 2 && status().connections == 1);
    disconnect_peer(PHONE);
    assert(!ticket && !accepted);

    open_window();
    connect_peer(PHONE);
    uint32_t lan = network_pair_request();
    assert(lan && pairing_state(PHONE) == 5 && request_pairing(PHONE) == 0x85);
    disconnect_peer(PHONE);
    assert(ticket == lan);
    network_pair_finish(lan, true);

    // Do not enable host-wide SMP while a competing unbonded link remains.
    open_window();
    connect_peer(PHONE);
    connect_peer(MAC);
    assert(!request_pairing(PHONE));
    unsigned closes = central[MAC].closes;
    decision = 1;
    poll(NULL);
    assert(central[MAC].closes > closes && ble_hs_cfg.sm_sec_lvl == 1);
    assert(pairing_state(PHONE) == 2 && request_pairing(MAC) == 0x85);
    disconnect_peer(MAC);
    assert(ble_hs_cfg.sm_sec_lvl == 2 && pairing_state(PHONE) == 3);
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = PHONE);
    union ble_store_value v = {.sec = {.peer_addr = address(PHONE), .key_size = 16, .ltk_present = 1}};
    assert(ble_hs_cfg.store_write_cb(BLE_STORE_OBJ_TYPE_OUR_SEC, &v) == BLE_HS_EAUTHEN);
    v.sec.sc = 1;
    v.sec.key_size = 15;
    assert(ble_hs_cfg.store_write_cb(BLE_STORE_OBJ_TYPE_OUR_SEC, &v) == BLE_HS_EAUTHEN);
    assert(!save_bond(PHONE, BLE_STORE_OBJ_TYPE_OUR_SEC));
    assert(xh_ble_remove(phone_id) == ESP_ERR_INVALID_STATE && central[PHONE].our.ltk_present);
    assert(save_bond(MAC, BLE_STORE_OBJ_TYPE_PEER_SEC) == BLE_HS_EAUTHEN);
    disconnect_peer(PHONE);
    assert(!accepted && !ticket && !central[PHONE].our.ltk_present && !central[MAC].peer.ltk_present);

    // A late-disclosed identity must never replace an existing MITM bond.
    begin_pair(PHONE);
    central[MAC].our = central[MAC].peer = (struct ble_store_value_sec){
        .peer_addr = address(MAC), .key_size = 16, .ltk_present = 1, .sc = 1, .authenticated = 1};
    GAP(PARING_COMPLETE, .pairing_complete.conn_handle = PHONE);
    assert(save_bond(MAC, BLE_STORE_OBJ_TYPE_OUR_SEC) == BLE_HS_EAUTHEN);
    assert(save_bond(MAC, BLE_STORE_OBJ_TYPE_PEER_SEC) == BLE_HS_EAUTHEN);
    disconnect_peer(PHONE);
    assert(!accepted && !ticket && central[MAC].our.authenticated && central[MAC].peer.authenticated);
    central[MAC].our = central[MAC].peer = (struct ble_store_value_sec){0};
    puts("PASS shared pairing claim, competing links, 128-bit SC only, old MITM bond preservation");
}

static void test_two_centrals(void)
{
    begin_pair(PHONE);
    complete_pair(PHONE);
    assert(broadcasting && status().bonds == 1 && read_state(PHONE) == 0);
    subscribe(PHONE);
    begin_pair(MAC);
    complete_pair(MAC);
    assert(!broadcasting && status().connections == 2 && status().bonds == 2);
    test_management();
    assert(read_version(PHONE) == 0 && read_version(MAC) == 0);
    assert(write_chr(MAC, APP_VERSION, manifest, 1) == BLE_ATT_ERR_WRITE_NOT_PERMITTED);
    memset(app.version, 'x', sizeof(app.version));
    assert(read_version(PHONE) == BLE_ATT_ERR_UNLIKELY);
    strcpy(app.version, "1.1.0");
    assert(read_version(PHONE) == 0);
    assert(read_ota(PHONE) == 0 && read_ota(MAC) == 0);
    assert(write_chr(PHONE, OTA_CONTROL, manifest, sizeof(manifest)) == 0x81);
    assert(write_chr(MAC, OTA_CONTROL, manifest, sizeof(manifest)) == 0x81);
    assert(!ota.writes && !ota.busy);
    assert(request_pairing(PHONE) == 0x85 && !ticket);
    subscribe(MAC);
    assert(write_target(PHONE, 1, 20) == 0x80 && light.version == 1);
    assert(write_target(PHONE, 255, 38) == 0);
    assert(central[PHONE].notifications == 1 && central[MAC].notifications == 1);
    assert(central[PHONE].last[1] == 38 && central[PHONE].last[4] == 2);
    assert(!memcmp(central[PHONE].last, central[MAC].last, sizeof(data)));
    assert(!read_control(PHONE) && !memcmp(data, central[PHONE].last, sizeof(data)));
    assert(!read_control(MAC) && !memcmp(data, central[MAC].last, sizeof(data)));

    central[MAC].congested = true;
    ++light.version; // A change outside GATT.
    poll(NULL);
    assert(central[PHONE].notifications == 2 && central[MAC].notifications == 1);
    // A separate 03 read must leave the pending 04 notification intact.
    assert(!read_control(MAC) && data[4] == 3 && central[MAC].last[4] == 2);
    assert(read_state(MAC) == 0); // A subscribed read must not consume the pending notification.
    central[MAC].congested = false;
    poll(NULL);
    assert(central[PHONE].notifications == 2 && central[MAC].notifications == 2);
    assert(!memcmp(central[MAC].last, central[PHONE].last, sizeof(data)));
    puts("PASS protected 03 readback keeps the 04 subscription and pending notification");

    assert(!send_fragment(MAC, 5, 0, 2, "{}"));
    disconnect_peer(MAC);
    assert(atomic_load(&pending->refs) == 1);
    complete_job(200, "{}");
    assert(ota.disconnected == MAC);
    assert(broadcasting && status().connections == 1);
    assert(write_target(PHONE, 255, 40) == 0);
    assert(central[PHONE].notifications == 3 && central[MAC].notifications == 2);
    assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
}

static void test_live_name(void)
{
    assert(broadcasting && !strcmp(scan_name, desired_name));
    unsigned writes = scan_writes, closes = central[PHONE].closes;
    open_window();
    assert(scan_writes == writes);
    desired_name = "书房书桌左侧台灯 B9F8";
    assert(strlen(desired_name) == XH_BLE_NAME_MAX);
    fail_adv_stop = true;
    poll(NULL);
    assert(broadcasting && scan_writes == writes);
    fail_adv_stop = false;
    defer_host_update = true;
    poll(NULL);
    assert(!broadcasting && queued_update);
    defer_host_update = false;
    fail_gap_name = true;
    handlers[queued_update->dummy](queued_update);
    queued_update = NULL;
    assert(!broadcasting && strcmp(gap_name, desired_name));
    fail_gap_name = false;
    fail_scan_name = true;
    poll(NULL);
    assert(!broadcasting && !strcmp(gap_name, desired_name));
    fail_scan_name = false;
    poll(NULL);
    poll(NULL);
    assert(broadcasting && scan_writes == writes + 1 && !strcmp(scan_name, desired_name));
    assert(status().remaining_s == 180 && status().bonds == 2 && !read_state(PHONE));
    assert(central[PHONE].closes == closes && !reset_requests && !service_changes);
    network_pair_cancel();

    // A pending CONNECT and two occupied slots must both keep advertising off.
    broadcasting = false;
    desired_name = "台灯 B9F8";
    poll(NULL);
    assert(!broadcasting && !strcmp(gap_name, desired_name));
    GAP(CONNECT, .connect.conn_handle = MAC);
    encrypt(MAC);
    desired_name = "玄晖 B9F8";
    poll(NULL);
    assert(!broadcasting && !strcmp(gap_name, desired_name));
    assert(status().authenticated == 2 && status().bonds == 2 && !read_state(MAC) && !read_state(PHONE));
    disconnect_peer(MAC);
    assert(broadcasting && !strcmp(scan_name, desired_name));
    puts("PASS live GAP / scan response rename, retries, pairing window and both links preserved");
}

static void test_ota(void)
{
    assert(status().connections == 1 && broadcasting);
    ota_denied(MAC);
    operation = XH_RESETTING;
    ota_denied(PHONE);
    operation = XH_NORMAL;
    open_window();
    assert(write_chr(PHONE, OTA_CONTROL, manifest, sizeof(manifest)) == 0x81);
    network_pair_cancel();
    poll(NULL);

    uint8_t frame[XH_OTA_PACKET_SIZE + 1];
    for (unsigned i = 0; i < sizeof(frame); ++i) frame[i] = i;
    assert(write_chr(PHONE, OTA_CONTROL, frame, 0) == BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN);
    assert(write_chr(PHONE, OTA_DATA, frame, sizeof(frame)) == BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN);
    assert(!ota.writes);
    ota.result = BLE_ATT_ERR_INSUFFICIENT_RES;
    assert(write_chr(PHONE, OTA_CONTROL, manifest, sizeof(manifest)) == ota.result);
    assert(!ota.busy && broadcasting);
    ota.result = 0;
    assert(write_chr(PHONE, OTA_CONTROL, manifest, sizeof(manifest)) == 0);
    assert(ota.writes == 2 && !ota.is_data && ota.conn == PHONE && ota.len == sizeof(manifest));
    assert(!memcmp(ota.packet, manifest, sizeof(manifest)));
    assert(ota.busy && !broadcasting && request_pairing(PHONE) == 0x85);
    assert(xh_ble_clear() == ESP_ERR_INVALID_STATE);

    // A second central may reach CONNECT after the host has stopped advertising.
    unsigned closes = central[MAC].closes;
    GAP(CONNECT, .connect.conn_handle = MAC);
    assert(central[MAC].closes == closes + 1 && status().connections == 1);
    disconnect_peer(MAC);
    assert(ota.busy && !broadcasting);

    // Only the OTA owner should still be able to transfer during the update.
    operation = XH_UPDATING;
    assert(read_control(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_version(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_ota(PHONE) == 0);
    assert(write_chr(PHONE, OTA_DATA, frame, XH_OTA_PACKET_SIZE) == 0);
    assert(ota.writes == 3 && ota.is_data && ota.conn == PHONE && ota.len == XH_OTA_PACKET_SIZE);
    assert(!memcmp(ota.packet, frame, XH_OTA_PACKET_SIZE));
    unsigned disconnects = ota.disconnects;
    disconnect_peer(PHONE);
    assert(ota.disconnects == disconnects + 1 && ota.disconnected == PHONE && !ota.busy);
    assert(!broadcasting && !status().connections);
    ota_denied(PHONE);

    operation = XH_NORMAL;
    ble_hs_cfg.reset_cb(BLE_HS_ECONTROLLER);
    assert(ota.resets == 1 && !status().available);
    ble_hs_cfg.sync_cb();
    assert(service_changes == 1 && broadcasting && status().bonds == 2);
    // The phone was paired by older passkey firmware. Keep its MITM requirement.
    central[PHONE].peer.authenticated = central[PHONE].our.authenticated = true;
    connect_peer(PHONE);
    encrypt(PHONE);
    assert(pairing_state(PHONE) == 4 && !read_state(PHONE));
    central[PHONE].security.authenticated = false;
    assert(read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    central[PHONE].security.authenticated = true;
    subscribe(PHONE);
}

static void test_subscription_gap(void)
{
    unsigned mac = central[MAC].notifications, phone = central[PHONE].notifications;
    connect_peer(MAC);
    encrypt(MAC);
    // A write can also race the very first read and subscription.
    assert(read_state(MAC) == 0 && data[1] == 40);
    assert(write_target(PHONE, 255, 39) == 0);
    assert(central[MAC].notifications == mac);
    subscribe(MAC);
    assert(central[MAC].notifications == mac + 1 && central[MAC].last[1] == 39);

    // CoreBluetooth pauses notifications for readback. A change already
    // returned by that read must not produce a duplicate notification.
    unsubscribe(MAC);
    assert(write_target(PHONE, 255, 38) == 0);
    assert(read_state(MAC) == 0 && data[1] == 38);
    subscribe(MAC);
    poll(NULL);
    assert(central[MAC].notifications == mac + 1);

    // The last two writes occur after the snapshot. No further write or
    // manual refresh should be needed to converge on the final target.
    unsubscribe(MAC);
    assert(read_state(MAC) == 0 && data[1] == 38);
    assert(write_target(PHONE, 255, 37) == 0);
    assert(write_target(PHONE, 255, 40) == 0);
    assert(central[MAC].notifications == mac + 1);
    subscribe(MAC);
    poll(NULL);
    assert(central[MAC].notifications == mac + 2 && central[MAC].last[1] == 40);
    assert(central[PHONE].notifications == phone + 4);
    assert(!memcmp(central[PHONE].last, central[MAC].last, sizeof(data)));
    disconnect_peer(MAC);
}

static void test_pairing_slot(void)
{
    // One free slot is sufficient. Never kick the only connected client.
    unsigned phone = central[PHONE].closes, mac = central[MAC].closes;
    open_window();
    assert(broadcasting && status().connections == 1 && status().authenticated == 1);
    assert(central[PHONE].closes == phone && read_state(PHONE) == 0);
    network_pair_cancel();
    poll(NULL);

    // PHONE joined first. Opening SW1 must revoke it even if the controller
    // delays DISCONNECT. A second tick must not evict MAC as well.
    connect_peer(MAC);
    encrypt(MAC);
    assert(status().authenticated == 2 && !broadcasting);
    open_window();
    assert(central[PHONE].closes > phone);
    poll(NULL);
    assert(!broadcasting && status().connections == 1); // Still waiting for the actual GAP disconnect.
    assert(central[MAC].closes == mac && read_state(MAC) == 0);
    assert(status().authenticated == 1 && read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    disconnect_peer(PHONE);
    assert(status().connections == 1 && broadcasting && status().bonds == 2);

    // The evicted client must not consume the reserved slot, even if the
    // controller restores its LTK before reporting CONNECT.
    phone = central[PHONE].closes;
    unsigned requests = central[PHONE].requests;
    broadcasting = false;
    defer_host_update = true;
    GAP(CONNECT, .connect.conn_handle = PHONE);
    // IDF still sends LE Set Data Length before processing queued host work.
    // Access must be revoked by now, but termination must wait for that work.
    assert(queued_update && central[PHONE].closes == phone);
    assert(request_pairing(PHONE) == 0x85 && read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    defer_host_update = false;
    handlers[queued_update->dummy](queued_update);
    queued_update = NULL;
    assert(central[PHONE].closes == phone + 1 && central[PHONE].requests == requests);
    assert(status().authenticated == 1 && status().connections == 1);
    disconnect_peer(PHONE);
    phone = central[PHONE].closes;
    broadcasting = false;
    encrypt(PHONE);
    assert(central[PHONE].closes > phone && read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    disconnect_peer(PHONE);
    assert(broadcasting && status().connections == 1 && central[MAC].closes == mac);

    connect_peer(TABLET);
    assert(pairing_state(TABLET) == 1 && !request_pairing(TABLET));
    uint32_t claim = ticket;
    poll(NULL);
    assert(claim && claim == ticket && pairing_state(TABLET) == 2);
    assert(!central[TABLET].closes && central[MAC].closes == mac);
    assert(read_state(MAC) == 0 && status().authenticated == 1);
    approve(TABLET);
    complete_pair(TABLET);
    assert(status().authenticated == 2 && status().bonds == 3 && !broadcasting);

    // MAC is now the oldest connection in the second array slot. Do not
    // select by table index or by the numeric order of connection handles.
    disconnect_peer(TABLET);
    connect_peer(PHONE);
    encrypt(PHONE);
    phone = central[PHONE].closes;
    open_window();
    assert(central[MAC].closes > mac && central[PHONE].closes == phone);
    disconnect_peer(MAC);
    now += 180000000;
    poll(NULL);
    assert(!status().remaining_s && broadcasting && read_state(PHONE) == 0);
    connect_peer(MAC);
    encrypt(MAC);
    assert(!broadcasting && status().authenticated == 2);
    disconnect_peer(MAC);
    disconnect_peer(PHONE);

    // A known client counts even before the encryption callback. Two
    // simultaneous reconnects cannot both start a security handshake.
    open_window();
    connect_peer(PHONE);
    assert(broadcasting && !status().authenticated);
    mac = central[MAC].closes;
    requests = central[MAC].requests;
    broadcasting = false;
    GAP(CONNECT, .connect.conn_handle = MAC);
    assert(central[MAC].closes > mac && central[MAC].requests == requests);
    disconnect_peer(MAC);
    encrypt(PHONE);
    assert(status().authenticated == 1 && broadcasting);
    disconnect_peer(PHONE);

    // A new client can arrive first. Its pending SW2 request survives
    // a bonded reconnect, including the period before encryption returns.
    connect_peer(GUEST);
    assert(!request_pairing(GUEST));
    claim = ticket;
    assert(claim && pairing_state(GUEST) == 2);
    connect_peer(PHONE);
    assert(ticket == claim && pairing_state(GUEST) == 2);
    encrypt(PHONE);
    poll(NULL);
    assert(!central[GUEST].closes && ticket == claim && pairing_state(GUEST) == 2);
    assert(status().connections == 2 && status().authenticated == 1 && read_state(PHONE) == 0);
    network_pair_cancel();
    poll(NULL);
    assert(central[GUEST].closes && !ticket && !accepted && !status().remaining_s);
    disconnect_peer(GUEST);
    assert(!central[GUEST].our.ltk_present && !central[GUEST].peer.ltk_present);
    connect_peer(MAC);
    encrypt(MAC);
    assert(status().authenticated == 2 && !broadcasting);
    disconnect_peer(MAC);
    subscribe(PHONE);
    puts("PASS SW1 oldest-link eviction, reserved new bond slot, SW2 approval and dual reconnect");
}

// CoreBluetooth can read 09 over an unresolved private address before GAP
// reports CONNECT. Make both records visible again for the later callback.
static void read_before_identity(unsigned h)
{
    assert(broadcasting && central[h].our.ltk_present && central[h].peer.ltk_present);
    broadcasting = false;
    central[h].our.ltk_present = central[h].peer.ltk_present = false;
    assert(pairing_state(h) == 1 && !ticket);
    central[h].our.ltk_present = central[h].peer.ltk_present = true;
}

static void test_late_identity(void)
{
    open_window();
    unsigned phone = central[PHONE].closes;
    for (unsigned event = 0; event < 3; event++) {
        unsigned closes = central[MAC].closes, requests = central[MAC].requests;
        read_before_identity(MAC);
        if (event == 0) GAP(CONNECT, .connect.conn_handle = MAC);
        else if (event == 1) encrypt(MAC);
        else GAP(IDENTITY_RESOLVED, .identity_resolved = {.conn_handle = MAC, .peer_id_addr = address(MAC)});
        assert(central[MAC].closes == closes + 1 && central[MAC].requests == requests);
        assert(central[PHONE].closes == phone && !read_state(PHONE));
        assert(!broadcasting && status().connections == 1 && status().authenticated == 1);
        assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR && request_pairing(MAC) == 0x85);
        disconnect_peer(MAC);
    }
    // When the bonded slot is free the very same identity can reconnect.
    disconnect_peer(PHONE);
    read_before_identity(MAC);
    GAP(IDENTITY_RESOLVED, .identity_resolved = {.conn_handle = MAC, .peer_id_addr = address(MAC)});
    assert(pairing_state(MAC) == 6 && !ticket);
    GAP(CONNECT, .connect.conn_handle = MAC);
    encrypt(MAC);
    assert(pairing_state(MAC) == 4 && status().authenticated == 1 && !read_state(MAC));
    disconnect_peer(MAC);
    network_pair_cancel();
    poll(NULL);
    puts("PASS delayed bond identification on CONNECT, ENC_CHANGE and IDENTITY_RESOLVED");
}

static void test_sw2_waits_for_disconnect(void)
{
    open_window();
    connect_peer(GUEST);
    assert(!request_pairing(GUEST) && broadcasting);
    unsigned initial = central[GUEST].requests;
    decision = 1;
    fail_adv_stop = true;
    poll(NULL);
    assert(broadcasting && ble_hs_cfg.sm_sec_lvl == 1 && central[GUEST].requests == initial);
    fail_adv_stop = false;
    poll(NULL);
    assert(!broadcasting && ble_hs_cfg.sm_sec_lvl == 2 && central[GUEST].requests == initial + 1);
    disconnect_peer(GUEST);

    for (unsigned already_closing = 0; already_closing < 2; ++already_closing) {
        open_window();
        connect_peer(PHONE); // Known but not encrypted yet.
        connect_peer(GUEST);
        assert(!request_pairing(GUEST));
        uint32_t claim = ticket;
        unsigned requests = central[GUEST].requests, closes = central[PHONE].closes;
        if (already_closing) GAP(PASSKEY_ACTION, .passkey.conn_handle = PHONE);
        decision = 1;
        poll(NULL);
        assert(central[PHONE].closes == closes + 1 && status().connections == 1);
        // Late encryption cannot revive a retiring link or enable host-wide SMP.
        encrypt(PHONE);
        poll(NULL);
        assert(!broadcasting && !status().authenticated && ble_hs_cfg.sm_sec_lvl == 1);
        assert(ticket == claim && pairing_state(GUEST) == 2 && central[GUEST].requests == requests);
        assert(central[PHONE].closes == closes + 1 && read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
        disconnect_peer(PHONE);
        assert(ble_hs_cfg.sm_sec_lvl == 2 && ticket == claim && pairing_state(GUEST) == 3);
        assert(central[GUEST].requests == requests + 1 && !broadcasting);
        disconnect_peer(GUEST);
        assert(!ticket && !accepted && ble_hs_cfg.sm_sec_lvl == 1);
    }
    connect_peer(PHONE);
    encrypt(PHONE);
    subscribe(PHONE);
    puts("PASS SW2 defers fresh SMP until unencrypted or retiring known link disconnects");
}

static void test_full_bond_store(void)
{
    begin_pair(GUEST);
    complete_pair(GUEST);
    disconnect_peer(GUEST);
    begin_pair(FIFTH);
    complete_pair(FIFTH);
    assert(status().bonds == CONFIG_BT_NIMBLE_MAX_BONDS && status().authenticated == 2);
    unsigned phone = central[PHONE].closes, fifth = central[FIFTH].closes;
    open_window();
    poll(NULL);
    assert(central[PHONE].closes == phone && central[FIFTH].closes == fifth);
    assert(status().connections == 2 && status().authenticated == 2 && !broadcasting);
    assert(!read_state(PHONE) && !read_state(FIFTH));
    network_pair_cancel();
    poll(NULL);
    disconnect_peer(FIFTH);
    puts("PASS SW1 preserves both connections when the five-bond store is full");
}

static void test_link_sessions(void)
{
    char token[XH_WEB_SESSION_KEY_LEN + 1] = {0};
    memset(token, 'a', sizeof(token) - 1);
    assert(!send_fragment(PHONE, 1, 0, 2, "{}"));
    assert(management_attached(pending));
    uint64_t phone = pending->scope;
    session_issue(&web_sessions, token, now, phone);
    complete_job(200, "{}");
    check_reply(PHONE, 1, 200, "{}");

    connect_peer(MAC);
    encrypt(MAC);
    assert(!send_fragment(MAC, 1, 0, 2, "{}"));
    uint64_t mac = pending->scope;
    assert(mac > phone && !session_accepts(&web_sessions, token, now, mac));
    token[0] = 'b';
    session_issue(&web_sessions, token, now, mac);
    complete_job(200, "{}");
    check_reply(MAC, 1, 200, "{}");
    assert(!send_fragment(MAC, 2, 0, 2, "{}"));
    assert(pending->scope == mac && session_accepts(&web_sessions, token, now, mac));
    // Pending work must lose its ability to issue a token before purging.
    disconnect_peer(MAC);
    assert(!management_attached(pending));
    assert(!session_accepts(&web_sessions, token, now, mac));
    connect_peer(MAC);
    encrypt(MAC);
    complete_job(409, "{}");
    assert(read_fragment(MAC) == -BLE_ATT_ERR_UNLIKELY);
    assert(!send_fragment(MAC, 2, 0, 2, "{}"));
    assert(pending->scope > mac && !session_accepts(&web_sessions, token, now, pending->scope));
    complete_job(200, "{}");
    check_reply(MAC, 2, 200, "{}");
    disconnect_peer(MAC);
    token[0] = 'a';
    assert(session_accepts(&web_sessions, token, now, phone));
    puts("PASS BLE scope survives requests, expires on disconnect and changes on handle reuse");
}

static void test_early_encryption(void)
{
    // CoreBluetooth can restore encryption and CCCD before remote feature discovery ends.
    unsigned requests = central[MAC].requests;
    unsigned mac = central[MAC].notifications, phone = central[PHONE].notifications;
    broadcasting = false;
    encrypt(MAC);
    subscribe(MAC);
    GAP(CONNECT, .connect.conn_handle = MAC);
    assert(!broadcasting && status().connections == 2 && central[MAC].requests == requests);
    assert(read_state(MAC) == 0 && data[1] == 40);
    assert(write_target(MAC, 255, 41) == 0);
    assert(central[PHONE].notifications == phone + 1 && central[MAC].notifications == mac + 1);

    central[MAC].peer.sc = false;
    assert(read_control(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_version(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    ota_denied(MAC);
    central[MAC].peer.sc = true;
    central[MAC].security.encrypted = false;
    ota_denied(MAC);
    assert(read_version(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(write_target(MAC, 255, 42) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    ++light.version;
    poll(NULL);
    assert(central[PHONE].notifications == phone + 2 && central[MAC].notifications == mac + 1);
    disconnect_peer(MAC);
    broadcasting = false;
    encrypt(MAC);
    GAP(CONNECT, .connect = {.conn_handle = MAC, .status = BLE_HS_EAGAIN});
    assert(status().connections == 1 && broadcasting);

    operation = XH_UPDATING;
    poll(NULL);
    assert(!broadcasting && read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
    assert(request_pairing(PHONE) == 0x85);
    operation = XH_NORMAL;
    assert(xh_ble_clear() == ESP_OK && !status().bonds);
    assert(read_state(PHONE) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
}

static void test_boot_recovery(void)
{
    assert(!xh_ble_store_empty());
    flash_case = FLASH_NEW;
    fail_init = fail_services = fail_callout = 1;
    xh_ble_start();
    assert(port_starts == 3 && port_stops == 2 && !status().available);
    assert(xh_ble_store_empty());
    xh_ble_retry(); // No SW1 window.
    assert(port_starts == 3);
    until = now + 180000000;
    fail_init = 1;
    xh_ble_retry();
    xh_ble_retry();
    assert(port_starts == 4 && !status().available);
    now += 4000000;
    until = now + 180000000;
    flash_case = FLASH_OK;
    fail_arm = fail_address = fail_enumerate = 1;
    xh_ble_retry();
    xh_ble_start();
    assert(!xh_ble_store_empty());
    assert(port_starts == 5 && !fail_arm && !fail_address && !status().available && !broadcasting);
    poll(NULL);
    assert(!fail_enumerate && !status().available && !broadcasting);
    for (flash_case = FLASH_NEW; flash_case <= FLASH_PEER_ONLY; ++flash_case) {
        poll(NULL);
        assert(!status().available && status().incomplete_bonds && !broadcasting);
        assert(!xh_ble_store_empty() && !nvs_opened && xh_ble_clear_local() == ESP_ERR_INVALID_STATE);
    }
    flash_case = FLASH_OK;
    poll(NULL);
    assert(status().available && broadcasting && !reset_requests);
    network_pair_cancel();
    poll(NULL);
    assert(!broadcasting && !status().incomplete_bonds);
    puts("PASS bounded start retries, fresh SW1 recovery, timer, address and store failures");
    puts("PASS read-only Flash length, separate row counts, skipped last slot and denied setup on incomplete load");
}

static void reset_and_sync(void)
{
    broadcasting = false;
    for (int h = 0; h < MAX_HANDLE; ++h) central[h].security = (struct ble_gap_sec_state){0};
    ble_hs_cfg.reset_cb(reset_reason ? reset_reason : BLE_HS_ECONTROLLER);
    reset_reason = 0;
    ble_hs_cfg.sync_cb();
}

static struct ble_store_value_sec bond(unsigned h)
{
    return (struct ble_store_value_sec){.peer_addr = address(h), .sc = 1, .ltk_present = 1, .key_size = 16};
}

static void check_labels(const char *id, const char *name, const char *note)
{
    char saved_name[XH_DEVICE_NAME_MAX + 1], saved_note[XH_DEVICE_NAME_MAX + 1];
    assert(xh_ble_peer_labels(id, saved_name, saved_note) == ESP_OK);
    assert(!strcmp(saved_name, name) && !strcmp(saved_note, note) && !nvs_opened);
}

static void test_peer_labels(void)
{
    central[PHONE].our = central[PHONE].peer = bond(PHONE);
    central[MAC].our = central[MAC].peer = bond(MAC);
    reset_and_sync();
    check_labels(phone_id, "", "");
    assert(xh_ble_set_peer_label("1-00ab04030201", true, "wrong type") == ESP_ERR_NOT_FOUND);
    assert(xh_ble_set_peer_label("0-00AB04030201", true, "bad key") == ESP_ERR_INVALID_ARG);
    assert(xh_ble_set_peer_label(phone_id, false, "offline") == ESP_ERR_INVALID_STATE);
    assert(xh_ble_set_peer_label(phone_id, false, "") == ESP_ERR_INVALID_ARG);
    assert(xh_ble_set_peer_label(phone_id, true, "\n") == ESP_ERR_INVALID_ARG);
    assert(xh_ble_set_peer_label(phone_id, true, "　") == ESP_ERR_INVALID_ARG);
    const char limit[] = "一二三四五六七八九十一二三四五六";
    assert(strlen(limit) == XH_DEVICE_NAME_MAX);
    assert(xh_ble_set_peer_label(phone_id, true, limit) == ESP_OK);
    check_labels(phone_id, "", limit);
    char long_name[XH_DEVICE_NAME_MAX + 2];
    memset(long_name, 'a', sizeof(long_name) - 1);
    long_name[sizeof(long_name) - 1] = 0;
    assert(xh_ble_set_peer_label(phone_id, true, long_name) == ESP_ERR_INVALID_ARG);
    connect_peer(PHONE);
    encrypt(PHONE);
    connect_peer(MAC);
    encrypt(MAC);
    assert(xh_ble_set_peer_label(phone_id, false, "用户的电脑") == ESP_OK);
    assert(xh_ble_set_peer_label(mac_id, false, "用户的电脑") == ESP_OK);
    unsigned writes = label_writes;
    assert(xh_ble_set_peer_label(phone_id, false, "用户的电脑") == ESP_OK);
    assert(xh_ble_set_peer_label(phone_id, true, limit) == ESP_OK && label_writes == writes);
    assert(xh_ble_set_peer_label(phone_id, false, "新手机") == ESP_OK);
    check_labels(phone_id, "新手机", limit);
    check_labels(mac_id, "用户的电脑", "");
    assert(xh_ble_set_peer_label(phone_id, true, "") == ESP_OK);
    check_labels(phone_id, "新手机", "");
    assert(xh_ble_set_peer_label(mac_id, true, "书房") == ESP_OK);
    disconnect_peer(PHONE);
    disconnect_peer(MAC);
    reset_and_sync();
    check_labels(mac_id, "用户的电脑", "书房");
    check_labels(phone_id, "新手机", "");
    operation = XH_UPDATING;
    assert(xh_ble_set_peer_label(phone_id, true, "ota") == ESP_ERR_INVALID_STATE);
    operation = XH_RESETTING;
    assert(xh_ble_set_peer_label(phone_id, true, "reset") == ESP_ERR_INVALID_STATE);
    operation = XH_NORMAL;
    fail_label_write = true;
    assert(xh_ble_set_peer_label(mac_id, true, "写入失败") == ESP_FAIL);
    fail_label_write = false;
    fail_label_commit = true;
    assert(xh_ble_set_peer_label(mac_id, true, "提交失败") == ESP_FAIL);
    fail_label_commit = false;
    check_labels(mac_id, "用户的电脑", "书房");
    label_entry_t *entry = label_entry(saved_labels, mac_id);
    label_entry_t intact = *entry;
    for (unsigned mode = 0; mode < 4; ++mode) {
        if (mode == 0) --entry->len;
        if (mode == 1) entry->data[0] = 0xff;
        if (mode == 2) entry->data[0] = 0;
        if (mode == 3) memset(entry->data, 'a', sizeof(entry->data));
        char name[XH_DEVICE_NAME_MAX + 1], note[XH_DEVICE_NAME_MAX + 1];
        assert(xh_ble_peer_labels(mac_id, name, note) == ESP_FAIL && !*name && !*note);
        assert(xh_ble_set_peer_label(mac_id, true, "不可覆盖") == ESP_FAIL);
        check_labels(phone_id, "新手机", "");
        *entry = intact;
    }
    fail_label_erase = true;
    assert(xh_ble_remove(mac_id) == ESP_FAIL && status().bonds == 2);
    assert(xh_ble_clear() == ESP_FAIL && status().bonds == 2);
    fail_label_erase = false;
    check_labels(mac_id, "用户的电脑", "书房");
    assert(xh_ble_remove(mac_id) == ESP_OK && !label_entry(saved_labels, mac_id));
    check_labels(phone_id, "新手机", "");

    // Simulate erasing just the keys on an old image, then re-pair at the
    // same address. An orphaned note cannot migrate across bond lifetimes.
    central[PHONE].our = central[PHONE].peer = (struct ble_store_value_sec){0};
    reset_and_sync();
    assert(label_entry(saved_labels, phone_id));
    begin_pair(PHONE);
    complete_pair(PHONE);
    check_labels(phone_id, "", "");
    assert(xh_ble_set_peer_label(phone_id, true, "平板") == ESP_OK);
    assert(xh_ble_clear() == ESP_OK && !label_entry(saved_labels, phone_id));
    disconnect_peer(PHONE);
    assert(!nvs_opened && !status().bonds);
    puts("PASS BLE typed peer names and notes, unchanged writes, reboot, persistence errors, unpair and re-pair");
}

static void test_remove_peer(void)
{
    central[PHONE].our = central[PHONE].peer = bond(PHONE);
    central[MAC].our = central[MAC].peer = bond(MAC);
    reset_and_sync();
    xh_ble_status_t s = status();
    assert(s.peer_count == 2 && !strcmp(s.peers[0].id, phone_id) && !strcmp(s.peers[1].id, mac_id));
    assert(!s.peers[0].connected && !s.peers[1].connected);
    const char *invalid[] = {NULL, "", "0", "0-00ab0403020", "0-00ab040302010", "1-03AB04030201",
                             "1:03ab04030201", "4-03ab04030201", "0-000000000000"};
    for (unsigned i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i)
        assert(xh_ble_remove(invalid[i]) == ESP_ERR_INVALID_ARG);
    assert(xh_ble_remove("0-03ab04030201") == ESP_ERR_NOT_FOUND);
    assert(xh_ble_remove("3-0000ffffdddd") == ESP_ERR_NOT_FOUND);
    operation = XH_UPDATING;
    assert(xh_ble_remove(mac_id) == ESP_ERR_INVALID_STATE);
    operation = XH_NORMAL;
    ota.busy = true;
    assert(xh_ble_remove(mac_id) == ESP_ERR_INVALID_STATE);
    ota.busy = false;
    reject_removal = true;
    assert(xh_ble_remove(mac_id) == ESP_ERR_INVALID_STATE);
    reject_removal = false;
    open_window();
    assert(xh_ble_remove(mac_id) == ESP_ERR_INVALID_STATE && status().remaining_s == 180);
    network_pair_cancel();
    poll(NULL);
    fail_adv_stop = true;
    assert(xh_ble_remove(mac_id) == ESP_ERR_INVALID_STATE && broadcasting);
    fail_adv_stop = false;
    flash_case = FLASH_IO;
    assert(xh_ble_remove(mac_id) == ESP_FAIL && !nvs_opened && !removing);
    flash_case = FLASH_OK;
    conflicting_mapping = true;
    assert(xh_ble_remove(mac_id) == ESP_FAIL && broadcasting);
    conflicting_mapping = false;
    skip_unpair = true;
    assert(xh_ble_remove(mac_id) == ESP_FAIL && status().peer_count == 2 && broadcasting);
    skip_unpair = false;
    defer_host_update = true;
    assert(xh_ble_remove(mac_id) == ESP_ERR_TIMEOUT && queued_update && status().busy);
    assert(xh_ble_set_peer_label(phone_id, true, "busy") == ESP_ERR_INVALID_STATE);
    assert(xh_ble_remove(phone_id) == ESP_ERR_INVALID_STATE);
    defer_host_update = false;
    handlers[queued_update->dummy](queued_update);
    queued_update = NULL;
    assert(!status().busy);

    // Link slots and bond table indices are deliberately in opposite order.
    connect_peer(MAC);
    assert(!status().peers[1].connected);
    encrypt(MAC);
    assert(status().peers[1].connected && !status().peers[0].connected);
    connect_peer(PHONE);
    encrypt(PHONE);
    assert(status().peers[0].connected && status().peers[1].connected);
    assert(!send_fragment(PHONE, 1, 0, 2, "{}"));
    uint64_t scope = pending->scope;
    char token[XH_WEB_SESSION_KEY_LEN + 1] = {0};
    memset(token, 'c', sizeof(token) - 1);
    session_issue(&web_sessions, token, now, scope);
    complete_job(200, "{}");
    check_reply(PHONE, 1, 200, "{}");
    assert(!send_fragment(MAC, 1, 0, 2, "{}"));
    unsigned mac_closes = central[MAC].closes, phone_closes = central[PHONE].closes;
    assert(xh_ble_remove(mac_id) == ESP_OK && !removing && !nvs_opened);
    assert(central[MAC].closes == mac_closes + 1 && central[PHONE].closes == phone_closes);
    assert(!management_attached(pending) && session_accepts(&web_sessions, token, now, scope));
    complete_job(409, "{}");
    assert(!central[MAC].our.ltk_present && !central[MAC].peer.ltk_present);
    assert(central[PHONE].our.ltk_present && central[PHONE].peer.ltk_present);
    assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR && !read_state(PHONE));
    s = status();
    assert(s.authenticated == 1 && s.bonds == 1 && s.peer_count == 1);
    assert(s.peers[0].connected && !strcmp(s.peers[0].id, phone_id));
    assert(xh_ble_remove(mac_id) == ESP_ERR_NOT_FOUND);
    disconnect_peer(MAC);
    assert(broadcasting && !read_state(PHONE));
    disconnect_peer(PHONE);
    assert(!status().peers[0].connected);

    // A torn, peer-only row can also be removed without affecting another bond.
    central[MAC].peer = bond(MAC);
    reset_and_sync();
    assert(status().incomplete_bonds && status().peer_count == 2);
    assert(xh_ble_remove(mac_id) == ESP_OK && !status().incomplete_bonds && status().peer_count == 1);
    assert(xh_ble_remove(phone_id) == ESP_OK && !status().peer_count && !broadcasting);
    puts("PASS identity list, busy and stale removal, isolated active-link revocation and orphan removal");
}

static void test_stuck_disconnect(void)
{
    fail_delete = false;
    central[PHONE].our = central[PHONE].peer = bond(PHONE);
    central[MAC].our = central[MAC].peer = bond(MAC);
    reset_and_sync();
    for (int mode = 0; mode < 2; ++mode) {
        connect_peer(PHONE);
        encrypt(PHONE);
        connect_peer(MAC);
        encrypt(MAC);
        open_window();
        unsigned resets = reset_requests;
        assert(!broadcasting && status().authenticated == 1 && !status().incomplete_bonds);
        if (!mode) {
            GAP(TERM_FAILURE, .term_failure = {.conn_handle = PHONE, .status = 1});
            assert(reset_reason == BLE_HS_ECONTROLLER);
        } else {
            now += 4999999;
            poll(NULL);
            assert(!reset_reason && !broadcasting && status().available);
            ++now;
            poll(NULL);
            assert(reset_reason == BLE_HS_ETIMEOUT);
        }
        poll(NULL);
        assert(!status().available && !broadcasting && reset_requests == resets + 1);
        assert(read_state(MAC) == BLE_ATT_ERR_INSUFFICIENT_AUTHOR);
        assert(xh_ble_clear() == ESP_ERR_INVALID_STATE);
        reset_and_sync();
        assert(status().available && !status().connections && status().bonds == 2);
        assert(broadcasting && status().remaining_s > 0);
        network_pair_cancel();
        poll(NULL);
    }
    connect_peer(PHONE);
    encrypt(PHONE);
    assert(xh_ble_clear_local() == ESP_ERR_INVALID_STATE && !read_state(PHONE));
    unsigned resets = reset_requests;
    fail_arm = 1;
    poll(NULL);
    assert(status().authenticated == 1 && !fail_arm && resets == reset_requests);
    fail_arm = 6;
    poll(NULL);
    assert(reset_requests == resets + 1 && !status().available);
    reset_and_sync();
    assert(!fail_arm && !status().available && !broadcasting);
    now += 4000000;
    decision = 0;
    until = now + 180000000;
    xh_ble_retry();
    assert(reset_requests == resets + 1 && status().available && broadcasting && status().bonds == 2);
    network_pair_cancel();
    poll(NULL);
    puts("PASS TERM_FAILURE, lost disconnect and failed timer recover through host resynchronization");
}

static void test_clear_recovery(void)
{
    // Simulate interrupted NVS writes without discarding a healthy peer.
    central[PHONE].our = (struct ble_store_value_sec){0};
    central[TABLET].our = bond(TABLET);
    reset_and_sync();
    assert(status().bonds == 2 && status().incomplete_bonds && broadcasting);
    assert(xh_ble_set_peer_label(mac_id, true, "侧键清除") == ESP_OK);
    connect_peer(MAC);
    encrypt(MAC);
    connect_peer(GUEST);
    pairing_unavailable(GUEST);
    open_window();
    pairing_unavailable(GUEST);
    assert(pairing_state(MAC) == 4 && !read_state(MAC));
    network_pair_cancel();
    disconnect_peer(GUEST);
    flash_case = FLASH_IO;
    assert(xh_ble_clear_local() == ESP_FAIL && !read_state(MAC) && !nvs_opened);
    flash_case = FLASH_OK;
    defer_host_update = true;
    assert(xh_ble_clear_local() == ESP_ERR_TIMEOUT);
    assert(queued_update && xh_ble_clear() == ESP_ERR_INVALID_STATE);
    defer_host_update = false;
    handlers[queued_update->dummy](queued_update);
    queued_update = NULL;
    assert(status().bonds == 2 && status().incomplete_bonds && !read_state(MAC));
    assert(xh_ble_clear_local() == ESP_OK);
    assert(!label_entry(saved_labels, mac_id));
    disconnect_peer(MAC);
    assert(!status().bonds && !status().incomplete_bonds && !broadcasting);
    assert(!central[PHONE].peer.ltk_present && !central[TABLET].our.ltk_present);
    central[PHONE].peer = bond(PHONE);
    reset_and_sync();
    assert(status().bonds == 1 && status().incomplete_bonds);
    assert(xh_ble_clear() == ESP_OK && !central[PHONE].peer.ltk_present);
    assert(!status().bonds && !status().incomplete_bonds);
    for (unsigned i = 0; i < MAX_HANDLE; ++i) central[i].our = central[i].peer = bond(i);
    reset_and_sync();
    assert(status().bonds == CONFIG_BT_NIMBLE_MAX_BONDS && !status().incomplete_bonds);
    assert(xh_ble_clear_local() == ESP_OK && !status().bonds && !broadcasting);
    assert(xh_ble_clear_local() == ESP_ERR_INVALID_STATE);
    central[PHONE].our = central[PHONE].peer = bond(PHONE);
    reset_and_sync();
    fail_delete = true;
    assert(xh_ble_clear() == ESP_FAIL);
    // Empty RAM after a failed Flash erase cannot authorize initial setup.
    fail_delete = false;
    assert(!status().bonds && status().incomplete_bonds);
    assert(xh_ble_clear() == ESP_FAIL && xh_ble_clear_local() == ESP_FAIL);
    reset_and_sync();
    open_window();
    assert(!broadcasting && status().incomplete_bonds);
    puts("PASS interrupted bond store, authorized local recovery and cancelled late clear");
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "delete")) {
        central[PHONE].our = central[PHONE].peer = bond(PHONE);
        central[MAC].our = central[MAC].peer = bond(MAC);
        xh_ble_start();
        fail_delete = true;
        assert(xh_ble_remove(phone_id) == ESP_FAIL && !removing);
        assert(!status().peer_count && status().incomplete_bonds);
        connect_peer(MAC);
        encrypt(MAC);
        connect_peer(PHONE);
        pairing_unavailable(PHONE);
        assert(pairing_state(MAC) == 4 && !read_state(MAC));
        assert(xh_ble_remove(phone_id) == ESP_FAIL && xh_ble_clear() == ESP_FAIL);
        puts("PASS unreported Flash failure during single removal blocks further erases");
        return 0;
    }
    // Boot is deliberately single-shot. Each preflight runs in a fresh process.
    if (argc > 1) {
        assert(argc == 2 && strlen(argv[1]) == 1);
        flash_case = argv[1][0] - '0';
        assert(flash_case <= FLASH_PEER_ONLY);
        fail_init = 3;
        xh_ble_start();
        assert(!nvs_opened && !status().available && !broadcasting);
        assert(xh_ble_store_empty() == (flash_case == FLASH_OK || flash_case == FLASH_NEW));
        return 0;
    }
    test_boot_recovery();
    assert(!ble_hs_cfg.sm_mitm && ble_hs_cfg.sm_sc && !ble_hs_cfg.sm_sc_only && ble_hs_cfg.sm_bonding);
    assert(ble_hs_cfg.sm_io_cap == BLE_HS_IO_NO_INPUT_OUTPUT && ble_hs_cfg.sm_sec_lvl == 1);
    assert(!service_changes);
    test_window_and_storage();
    test_pair_isolation();
    test_two_centrals();
    test_live_name();
    test_ota();
    test_subscription_gap();
    test_pairing_slot();
    test_late_identity();
    test_sw2_waits_for_disconnect();
    test_full_bond_store();
    test_link_sessions();
    test_early_encryption();
    assert(!web_sessions.slots[0].active); // Forced close during bond removal.
    test_peer_labels();
    test_remove_peer();
    test_stuck_disconnect();
    test_clear_recovery();
    puts("PASS BLE pairing window, bond failures, dual subscriptions, readback races, protected version, OTA admission and early encryption");
}
