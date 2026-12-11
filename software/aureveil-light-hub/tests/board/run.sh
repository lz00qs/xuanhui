#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin=$(mktemp "${TMPDIR:-/tmp}/hub-board.XXXXXX")
trap 'rm -f "$bin"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -Ifakes -I../../main \
    ../../main/board.c test_board.c -o "$bin"

# Fresh process for each boot, including failures that must latch until reset.
for case_name in normal en_config dim_gpio timer frequency warm cool inputs duty en_high \
                 release set_duty update_duty off
do
    "$bin" "$case_name"
    echo "PASS $case_name"
done
