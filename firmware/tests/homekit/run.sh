#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-homekit.XXXXXX")
trap 'rm -f "$bin"' EXIT
set -- -std=c11 -Wall -Wextra -Werror -pedantic -I../board/fakes -I../../main
if [ "${SANITIZE:-0}" = 1 ]; then
    set -- "$@" -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
fi
"${CC:-cc}" "$@" ../../main/homekit-policy.c test-homekit.c -o "$bin"
"$bin"
"${CC:-cc}" "$@" -Ifakes -I../wheel/fakes -I../settings/fakes -include ../api/fakes/esp_system.h \
    ../../main/homekit-policy.c ../../main/homekit-store.c test-store.c -o "$bin"
"$bin"
"$bin" write

# Select the same patched SDK as sdk.cmake, even after incremental builds.
patch_id=$(python3 -c 'import hashlib; print(hashlib.sha256(open("../../homekit/sdk.patch", "rb").read()).hexdigest()[:12])')
set -- ../../build-8s/hap-"$patch_id"/esp-homekit-sdk-*/components/homekit/esp_hap_core/src "$@"
sdk=$1
shift
if [ ! -f "$sdk/esp_hap_pairings.c" ]; then
    echo 'SKIP SDK pairing tests until the 8S build has prepared the current patch'
    exit 0
fi
headers=$(mktemp -d "${TMPDIR:-/tmp}/xh-hap.XXXXXX")
trap 'rm -f "$bin" "$headers"/*.h; rmdir "$headers"' EXIT
for name in hap esp_hap_database esp_hap_main esp_mfi_debug esp_hap_pair_setup; do
    : > "$headers/$name.h"
done
"${CC:-cc}" "$@" -std=gnu11 -Wno-pedantic -Wno-unused-parameter -Wno-deprecated-declarations \
    -I"$headers" -I"$sdk" -I"$sdk/priv_includes" test-pairings.c -o "$bin"
"$bin"
