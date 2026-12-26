#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-settings.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -Ifakes -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/settings-policy.c ../../main/settings-store.c ../../main/light.c \
    ../../main/wheel.c ../../main/power-policy.c ../../main/pd-policy.c test-settings.c -lm -o "$bin"
"$bin"
set -- "$@" -Wno-unused-parameter -include startup-host.h -I../wheel/fakes \
    -I../ble-ota/fakes -I../api/fakes -I../homekit/fakes -I../../managed_components/espressif__cjson/cJSON
for variant in -DXH_BLE_CONTROL=1 -DXH_LOAD_BENCH=1; do
    "${CC:-cc}" "$@" "$variant" ../../main/main.c ../../main/settings.c \
        ../../main/settings-policy.c test-startup.c -o "$bin"
    for path in transient init marker network gpio rollback no-fallback unwritable runtime \
        no-buttons no-settings no-power control-rollback control-no-fallback \
        gpio-only idle-failed pd-failed; do
        "$bin" "$path"
    done
done
