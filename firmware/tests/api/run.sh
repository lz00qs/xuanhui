#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-api.XXXXXX")
trap 'rm -f "$bin" "$bin.o"' EXIT
json=../../managed_components/espressif__cjson/cJSON
set -- -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../board/fakes -I../../main -I"$json"
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" -I../settings/fakes -I../wheel/fakes -DXH_BLE_CONTROL=1 test-pair-mode.c -o "$bin"
"$bin"
# Apple marks sprintf in the vendor source as deprecated. Keep Werror for our code.
"${CC:-cc}" "$@" -Wno-deprecated-declarations -c "$json/cJSON.c" -o "$bin.o"
set -- "$@" "$bin.o" ../../main/light-api.c ../../main/light.c \
    ../../main/pd-policy.c ../../main/power-control.c ../../main/power-policy.c \
    ../../main/wheel.c
"${CC:-cc}" "$@" -DXH_LOAD_BENCH=1 test-api.c -lm -o "$bin"
"$bin"
"${CC:-cc}" "$@" -I../wheel/fakes -I../settings/fakes -DXH_BLE_CONTROL=1 -Wno-unused-parameter \
    ../../main/power.c ../../main/power-selftest.c ../../main/settings-policy.c \
    ../../main/lamp-control.c ../../main/ble-protocol.c ../../main/homekit-policy.c test-switch.c -lm -o "$bin"
"$bin"
for board in "" "-DXH_DEV_BOARD=1"; do
    "${CC:-cc}" "$@" -I../wheel/fakes -I../settings/fakes -DXH_BLE_CONTROL=1 -DXH_TEST_REBOOT=1 $board -Wno-unused-parameter \
        ../../main/power.c ../../main/power-selftest.c ../../main/settings-policy.c \
        ../../main/lamp-control.c test-pair.c -lm -o "$bin"
    "$bin"
    "$bin" fault
done
