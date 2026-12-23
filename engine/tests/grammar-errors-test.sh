#!/usr/bin/env bash
# Syntax-error messages under SCRAMBLE_GRAMMAR: what they leak about the
# grammar (and the dialect), measured by an attacker who sees error output
# (display_errors is on in an image without a php.ini).
#
# grammar-attack.php (run inside the image) builds a target dialect and six
# reference dialects of the same spelling, then mounts three attacks with
# about 30 probes in total:
#   fingerprint  one vanilla-order probe per construct, error output matched
#                against the references: bits of the grammar choice learned
#   prefix       candidate statement order + a sentinel line that is always a
#                syntax error: the error LINE says whether the candidate
#                parsed (an adaptive, line-number oracle)
#   decode       `$x = 1 <dialect token>;`: does the message name the token by
#                its vanilla name (a translation of the dialect)?
# twice: "hidden" (the shipped parser: no ", expecting ..." list, tokens named
# by their dialect spelling) and "control" (EE_GRAMMAR_KEEP_EXPECTED=1: the
# vanilla bison messages).
#
# Asserted: hidden never prints an expected-token list or a vanilla token name;
# control does (the control still leaks); hidden's fingerprint learns fewer bits
# than control's; every message is still "Parse error: syntax error,
# unexpected ... on line N". The prefix attack is a documented limit (it
# recovers the grammar in both modes); its numbers are printed, not asserted
# against. See engine/docs/grammar-scrambling.md, "Error messages".
#
#   IMG=<image built with SCRAMBLE_GRAMMAR=true> [TSEED=x] engine/tests/grammar-errors-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
# A fixed target grammar keeps the run deterministic. Hidden messages are a
# function of control's (same spelling, list dropped), so hidden <= control
# for every seed; for this one it is strictly less.
TSEED="${TSEED:-tseed1}"
port=$PORT_BASE

declare -A R
for mode in hidden control; do
    echo "== $mode"; port=$((port+1))
    start "ge-$mode" "$port" -v "$ENGINE_DIR/tests:/t:ro" --entrypoint sleep "$IMG" infinity
    out="$(docker exec "${CNAME_PREFIX}ge-$mode" php.vanilla /t/grammar-attack.php "$mode" "$TSEED" 2>&1)"
    if ! grep -q '^RESULT messages ' <<<"$out"; then fail "$mode: attack did not run"; echo "$out" | tail -30; continue; fi
    grep '^RESULT' <<<"$out" | sed 's/^/  /'
    while read -r _ k v; do R[$mode.$k]="$v"; done < <(grep '^RESULT' <<<"$out")
    t="$(docker exec "${CNAME_PREFIX}ge-$mode" cat "/tmp/att-$mode/transcript.txt")"
    bad="$(grep -E '^(PHP )?Parse error' <<<"$t" | grep -vE '^(PHP )?Parse error: syntax error(, unexpected .*)? in .* on line [0-9]+$' | head -3)"
    check "$mode: every message is 'Parse error: syntax error, unexpected X in F on line N'${bad:+ ($bad)}" test -z "$bad"
    if [ "$mode" = hidden ]; then
        echo "  sample: $(grep -m3 -o 'syntax error[^/]*' <<<"$t" | paste -sd'|' -)"
    fi
done

if [ -n "${R[hidden.messages]:-}" ] && [ -n "${R[control.messages]:-}" ]; then
    bits() { cut -d/ -f1 <<<"$1"; }
    check "hidden: no expected-token list (${R[hidden.messages_with_expecting]} of ${R[hidden.messages]} messages)" \
        [ "${R[hidden.messages_with_expecting]}" = 0 ]
    check "control: the expected-token list is there (${R[control.messages_with_expecting]} of ${R[control.messages]})" \
        [ "${R[control.messages_with_expecting]}" -gt 0 ]
    check "hidden: tokens not named by their vanilla name (${R[hidden.decode_vanilla_names]})" \
        [ "${R[hidden.decode_vanilla_names]%%/*}" = 0 ]
    check "hidden: tokens named by their dialect spelling (${R[hidden.decode_dialect_spelling]})" \
        [ "${R[hidden.decode_dialect_spelling]%%/*}" = "${R[hidden.decode_dialect_spelling]##*/}" ]
    check "control: vanilla token names translate the dialect (${R[control.decode_vanilla_names]})" \
        [ "${R[control.decode_vanilla_names]%%/*}" -gt 0 ]
    check "fingerprint: hidden learns fewer bits than control (${R[hidden.fingerprint_bits]} < ${R[control.fingerprint_bits]})" \
        awk -v a="$(bits "${R[hidden.fingerprint_bits]}")" -v b="$(bits "${R[control.fingerprint_bits]}")" 'BEGIN { exit !(a < b) }'
    check "fingerprint: no wrong identifications (hidden ${R[hidden.fingerprint_wrong]}, control ${R[control.fingerprint_wrong]})" \
        [ "${R[hidden.fingerprint_wrong]}${R[control.fingerprint_wrong]}" = 00 ]
    echo "  documented limit: the line-number prefix oracle recovers ${R[hidden.prefix_recovered]} constructs in" \
         "${R[hidden.prefix_probes]} probes with the list hidden (control ${R[control.prefix_recovered]} in" \
         "${R[control.prefix_probes]}); only display_errors=Off closes it"
fi
finish
