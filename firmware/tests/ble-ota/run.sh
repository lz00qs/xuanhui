#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-ble-ota.XXXXXX")
trap 'rm -f "$bin"' EXIT
idf="${IDF_PATH:-$HOME/.espressif/v6.1/esp-idf}/components"
if [ ! -f "$idf/esp_app_format/include/esp_app_desc.h" ]; then
    echo 'Set IDF_PATH to ESP-IDF 6.1.' >&2
    exit 1
fi
# Use the SDK's real image layout and a host libsodium development package.
set -- -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter -pedantic -Ifakes -I../api/fakes \
    -I../board/fakes -I../settings/fakes -I../wheel/fakes -I../../main \
    -isystem "$idf/esp_app_format/include" -isystem "$idf/bootloader_support/include" \
    -isystem "$idf/esp_common/include" '-DFORCE_INLINE_ATTR=static inline' \
    -DCONFIG_IDF_FIRMWARE_CHIP_ID=ESP_CHIP_ID_ESP32C3
sodium=${SODIUM_PREFIX:-/opt/homebrew/opt/libsodium}
if [ -d "$sodium" ]; then
    set -- "$@" -isystem "$sodium/include" -L"$sodium/lib"
fi
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
set -- "$@" ../../main/ota.c ../../main/settings-policy.c -lsodium
for board in "" "-DXH_DEV_BOARD=1" "-DXH_APP_TEST=1"; do
    "${CC:-cc}" "$@" -DXH_BLE_CONTROL=1 $board ../../main/ble-ota.c test-worker.c -o "$bin"
    "$bin"
    "$bin" raw
    "${CC:-cc}" -I../ota/fakes "$@" -DXH_BLE_CONTROL=1 $board ../ota/test-http.c -o "$bin"
    "$bin"
    "$bin" raw
done
"${CC:-cc}" -I../ota/fakes "$@" -DXH_LOAD_BENCH=1 ../ota/test-http.c -o "$bin"
"$bin" raw
