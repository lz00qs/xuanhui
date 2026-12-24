#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/xh-board.XXXXXX")
trap 'rm -f "$bin"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -Ifakes -I../wheel/fakes -I../../main \
    ../../main/board.c ../../main/pdm-ledc.c test-board.c -o "$bin"

# Fresh process for each boot, including failures that must latch until reset.
for case_name in fixture en_config dim_gpio timer frequency warm cool inputs duty en_high \
                 release set_duty update_duty off pullup pulldown density stalled mismatch pad_cool pad_warm
do
    "$bin" "$case_name"
    echo "PASS $case_name"
done
