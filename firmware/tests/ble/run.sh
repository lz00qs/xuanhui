#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-ble.XXXXXX")
trap 'rm -f "$bin"' EXIT
bt="${IDF_PATH:-$HOME/.espressif/v6.1/esp-idf}/components/bt"
nimble="$bt/host/nimble/nimble"
if [ ! -f "$nimble/nimble/host/include/host/ble_hs.h" ]; then
    echo "Set IDF_PATH to ESP-IDF 6.1 with the NimBLE submodule." >&2
    exit 1
fi
# Compile against the SDK's real GAP, GATT and store interfaces using its host-only NPL port.
set -- -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter \
    -Ifakes -I../api/fakes -I../board/fakes -I../wheel/fakes -I../homekit/fakes -I../../main \
    -isystem "$nimble/nimble/include" -isystem "$nimble/nimble/host/include" \
    -isystem "$nimble/nimble/host/services/gap/include" -isystem "$nimble/nimble/host/services/gatt/include" \
    -isystem "$nimble/porting/nimble/include" -isystem "$nimble/porting/npl/dummy/include" \
    -isystem "$bt/porting/include" \
    -isystem "$bt/../esp_app_format/include" -isystem "$bt/../esp_common/include" \
    '-DFORCE_INLINE_ATTR=static inline' \
    -DMYNEWT_VAL_BLE_SM_MAX_PROCS=2 -DMYNEWT_VAL_BLE_GATT_CSFC_SIZE=1 \
    -DCONFIG_BT_NIMBLE_MAX_CONNECTIONS=2 -DCONFIG_BT_CTRL_BLE_MAX_ACT=3 -DCONFIG_BT_NIMBLE_MAX_BONDS=5 \
    -DCONFIG_BT_NIMBLE_SM_SC=1 -DCONFIG_BT_NIMBLE_SM_SC_ONLY=0 -DCONFIG_BT_NIMBLE_NVS_PERSIST=1 \
    -DCONFIG_ESP_COEX_SW_COEXIST_ENABLE=1
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" -DXH_BLE_CONTROL=1 -include fakes/compat.h \
    ../../main/ble-control.c ../../main/ble-protocol.c ../../main/light.c test-control.c -lm -o "$bin"
for scenario in 0 1 2 3 4 5 6; do "$bin" "$scenario"; done
echo "PASS BLE host startup failure allows Wi-Fi setup only after verified empty preflight"
"$bin" delete
"$bin"
