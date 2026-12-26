#!/bin/sh
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/xh-network.XXXXXX")
trap 'rm -f "$work"/*.h "$work"/freertos/*.h "$work/test"; rmdir "$work/freertos" "$work"' EXIT
# The fake SDK is supplied by driver.h. Reuse the NVS, queue and mutex
# declarations shared with the other firmware tests.
mkdir "$work/freertos"
for name in esp_check esp_mac esp_netif esp_wifi mdns freertos/event_groups freertos/task; do
    : > "$work/$name.h"
done
set -- -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$work" -I../api/fakes -I../homekit/fakes -I../settings/fakes \
    -I../board/fakes -I../wheel/fakes -I../ble-ota/fakes -I../../main -include driver.h
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" -fsyntax-only ../../main/network.c
"${CC:-cc}" "$@" -DXH_BLE_CONTROL=1 -DCONFIG_BT_NIMBLE_MAX_BONDS=5 \
    ../../main/network.c ../../main/settings-policy.c test-network.c -o "$work/test"
for case in network-type network-long network-short network-string access-type access-conflict \
            maintenance-type maintenance-short radio pairing first-wifi clear restore reset \
            device-name invalid-name rename remote-pair remote-offline remote-conflicts; do
    "$work/test" "$case"
done
