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
# Over HTTP (mode "http", the container's own dialect, probes dropped into the
# served tree, only response bodies read), the prefix attack again:
#   default            display_errors is Off with a scrambled grammar (the
#                      entrypoint's conf.d file): no response carries an
#                      error, the oracle never fires, the attacker does no
#                      better than guessing; every probe's parse error is in
#                      `docker logs`
#   EE_DISPLAY_ERRORS=on (control): errors are shown again and the oracle
#                      recovers the whole grammar; the entrypoint warns
#   unknown value      display_errors stays Off, the oracle stays closed, every
#                      error is logged, and the entrypoint warns about the value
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

echo "== over HTTP: display_errors default/unknown (Off) vs EE_DISPLAY_ERRORS=on =="
declare -A H
for v in off on unknown; do
    port=$((port+1))
    case "$v" in
        on) start "ge-http-$v" "$port" -e EE_DISPLAY_ERRORS=on -v "$ENGINE_DIR/tests:/t:ro" "$IMG";;
        unknown) start "ge-http-$v" "$port" -e EE_DISPLAY_ERRORS=sometimes -v "$ENGINE_DIR/tests:/t:ro" "$IMG";;
        *) start "ge-http-$v" "$port" -v "$ENGINE_DIR/tests:/t:ro" "$IMG";;
    esac
    wait_http "$port" "" "ge-http-$v" || { fail "http $v: container not up"; logs "ge-http-$v" | tail -20; continue; }
    out="$(docker exec "${CNAME_PREFIX}ge-http-$v" php.vanilla /t/grammar-attack.php http x 2>&1)"
    grep -q '^RESULT http_probes ' <<<"$out" || { fail "http $v: attack did not run"; echo "$out" | tail -20; continue; }
    echo "  EE_DISPLAY_ERRORS=${v/off/(unset)}: $(grep '^RESULT' <<<"$out" | cut -d' ' -f2- | paste -sd',' - | sed 's/,/, /g')"
    while read -r _ k val; do H[$v.$k]="$val"; done < <(grep '^RESULT' <<<"$out")
    sleep 1
    H[$v.logged]="$(logs "ge-http-$v" | grep -cE 'PHP Parse error: +syntax error, unexpected .* in /var/www/scrambled/ga-.*\.php on line [0-9]+')"
    H[$v.ini]="$(docker exec "${CNAME_PREFIX}ge-http-$v" sh -c 'cat "$PHP_INI_DIR/conf.d/zz-encrypted-execution-grammar.ini" 2>/dev/null | grep -v "^;"')"
    H[$v.warn]="$(logs "ge-http-$v" | grep -c 'WARNING: EE_DISPLAY_ERRORS=on with a scrambled grammar')"
    H[$v.unknown_warn]="$(logs "ge-http-$v" | grep -c "WARNING: EE_DISPLAY_ERRORS='sometimes' not recognised: display_errors Off")"
    echo "    log: $(logs "ge-http-$v" | grep -m1 -oE '(grammar: display_errors Off.*|WARNING: EE_DISPLAY_ERRORS.*)')"
done
if [ -n "${H[off.http_probes]:-}" ] && [ -n "${H[on.http_probes]:-}" ] && [ -n "${H[unknown.http_probes]:-}" ]; then
    check "default: display_errors = Off written for the grammar (${H[off.ini]})" [ "${H[off.ini]}" = "display_errors = Off" ]
    check "default: no response body carries an error (${H[off.http_bodies_with_error]} of ${H[off.http_probes]})" \
        [ "${H[off.http_bodies_with_error]}" = 0 ]
    check "default: the line oracle never fires (${H[off.prefix_hits]} hits): recovered ${H[off.prefix_recovered]}, the same as guessing with no probe (${H[off.prefix_guess_baseline]})" \
        [ "${H[off.prefix_hits]}" = 0 -a "${H[off.prefix_recovered]}" = "${H[off.prefix_guess_baseline]}" ]
    check "default: every probe's parse error is in docker logs (${H[off.logged]} of ${H[off.http_probes]})" \
        [ "${H[off.logged]}" -ge "${H[off.http_probes]}" ]
    check "control EE_DISPLAY_ERRORS=on: no conf.d override, warning logged" [ -z "${H[on.ini]}" -a "${H[on.warn]}" -ge 1 ]
    check "control EE_DISPLAY_ERRORS=on: errors shown (${H[on.http_bodies_with_error]} of ${H[on.http_probes]}) and the oracle recovers the grammar (${H[on.prefix_recovered]}, ${H[on.prefix_hits]} hits)" \
        [ "${H[on.http_bodies_with_error]}" -gt 0 -a "${H[on.prefix_recovered]%%/*}" = "${H[on.prefix_recovered]##*/}" ]
    check "unknown EE_DISPLAY_ERRORS: display_errors = Off and warning logged (${H[unknown.ini]})" \
        [ "${H[unknown.ini]}" = "display_errors = Off" -a "${H[unknown.unknown_warn]}" -ge 1 ]
    check "unknown EE_DISPLAY_ERRORS: no response body carries an error (${H[unknown.http_bodies_with_error]} of ${H[unknown.http_probes]})" \
        [ "${H[unknown.http_bodies_with_error]}" = 0 ]
    check "unknown EE_DISPLAY_ERRORS: the line oracle never fires (${H[unknown.prefix_hits]} hits): recovered ${H[unknown.prefix_recovered]}, the same as guessing (${H[unknown.prefix_guess_baseline]})" \
        [ "${H[unknown.prefix_hits]}" = 0 -a "${H[unknown.prefix_recovered]}" = "${H[unknown.prefix_guess_baseline]}" ]
    check "unknown EE_DISPLAY_ERRORS: every probe's parse error is in docker logs (${H[unknown.logged]} of ${H[unknown.http_probes]})" \
        [ "${H[unknown.logged]}" -ge "${H[unknown.http_probes]}" ]
fi
finish
