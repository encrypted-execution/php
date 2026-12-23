#!/usr/bin/env bash
# Grammar scrambling (SCRAMBLE_GRAMMAR=true): the dialect's statement
# structure differs, not only its spelling.
#   * over GSEEDS grammar seeds (same lexical seed): the toy programs and the
#     regression corpus (difftest/cases, incl. grammar_lines.php: __LINE__,
#     getLine(), warnings, reflection start/end lines, doc comments, heredoc,
#     inline HTML, alternative syntax) give byte-identical output to vanilla
#   * negative: the same code transformed LEXICALLY only (vanilla statement
#     order, dialect spelling) is rejected by the grammar-scrambled parser
#   * control: that lexical-only code runs under the grammar-OFF dialect of
#     the same lexical seed
#   * cross-container: two containers with the same SCRAMBLE_SEED but
#     different SCRAMBLE_GRAMMAR_SEED have the same spelling and a different
#     grammar; code transformed for one is rejected by the other
#
#   IMG=<image built with SCRAMBLE_GRAMMAR=true> [GSEEDS="1 2 3"] engine/tests/grammar-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
GSEEDS="${GSEEDS:-1 2 3}"
MAP=/var/lib/encrypted-execution/token-map.json
PROG='<?php
function fib(int $n): int { if ($n < 2) { return $n; } return fib($n - 1) + fib($n - 2); }
$s = 0; for ($i = 0; $i < 10; $i++) { $s += fib($i); }
foreach ([1, 2] as $k => $v) { while ($v-- > 0) { $s++; } }
echo "grammar-", "probe ", $s, "\n";'

echo "== one container, grammar seeds: $GSEEDS =="
start gr "$PORT_BASE" -v "$ENGINE_DIR/toy:/toy:ro" -v "$ENGINE_DIR/difftest:/difftest:ro" --entrypoint sleep "$IMG" infinity
g() { docker exec -i "${CNAME_PREFIX}gr" bash -c "$1" 2>&1; }
build() { # grammar(on|off) grammar-seed
    g "SCRAMBLE_SEED=gr-lex SCRAMBLE_GRAMMAR=$1 SCRAMBLE_GRAMMAR_SEED=$2 ee-build-dialect --scanner-opt O1 >/tmp/b.log 2>&1 \
       && cp /usr/local/bin/php.scrambled /usr/local/bin/php || { tail -20 /tmp/b.log; exit 1; }"
}
printf '%s\n' "$PROG" | g 'cat > /tmp/prog.php'
want="$(g 'php.vanilla /tmp/prog.php')"
for s in $GSEEDS; do
    out="$(build on "$s")" || { fail "seed $s: dialect build failed"; echo "$out"; continue; }
    echo "  seed $s: $(g "grep '\"@grammar\\.' $MAP | tr -d ' \n'")"
    fails="$(g 'for f in /toy/*.php; do
        a="$(php.vanilla $f 2>&1)"
        php.vanilla /usr/local/bin/ee-transform.php $f /tmp/t.php '"$MAP"' >/dev/null 2>/tmp/terr || echo "transform:$f"
        [ -s /tmp/terr ] && echo "transform-stderr:$f:$(head -1 /tmp/terr)"
        b="$(php /tmp/t.php 2>&1)"; [ "$a" = "$b" ] || echo "$(basename $f)"
        php -l $f >/dev/null 2>&1 && echo "untransformed-accepted:$(basename $f)"
    done')"
    check "seed $s: toy programs identical to vanilla, originals rejected${fails:+ ($fails)}" test -z "$fails"
    cases="$(g '/difftest/cases.sh')"
    check "seed $s: regression corpus ($(tail -1 <<<"$cases"))" grep -q 'RESULT: [0-9]* passed, 0 failed' <<<"$cases"
    grep '^FAIL' -A12 <<<"$cases" | head -40
    # negative: lexical-only transform (vanilla statement order)
    neg="$(g "php.vanilla -r '\$m = json_decode(file_get_contents(\"$MAP\"), true);
        foreach (array_keys(\$m) as \$k) { if (str_starts_with(\$k, \"@grammar.\")) unset(\$m[\$k]); }
        file_put_contents(\"/tmp/lex.json\", json_encode(\$m));' &&
        php.vanilla /usr/local/bin/ee-transform.php /tmp/prog.php /tmp/lex.php /tmp/lex.json >/dev/null && php /tmp/lex.php")"
    if grep -q 'grammar-probe' <<<"$neg"; then fail "seed $s: lexical-only (vanilla statement order) code EXECUTED"
    else check "seed $s: lexical-only code (vanilla statement order) rejected: $(grep -o 'Parse error: [^/]*' <<<"$neg" | head -1)" grep -q 'Parse error' <<<"$neg"; fi
    full="$(g "php.vanilla /usr/local/bin/ee-transform.php /tmp/prog.php /tmp/full.php $MAP >/dev/null && php /tmp/full.php")"
    check "seed $s: fully transformed code runs ($full)" [ "$full" = "$want" ]
done

echo "== control: grammar OFF, same lexical seed =="
out="$(build off 0)" || { fail "grammar-off build failed"; echo "$out"; }
lexoff="$(g "php.vanilla /usr/local/bin/ee-transform.php /tmp/prog.php /tmp/off.php $MAP >/dev/null && php /tmp/off.php")"
check "grammar off: map has no @grammar entries" sh -c "! docker exec ${CNAME_PREFIX}gr grep -q '\"@grammar\\.' $MAP"
check "grammar off: the same lexical seed's lexical-only code runs ($lexoff)" [ "$lexoff" = "$want" ]
check "grammar off: lexical-only file of the last grammar-on seed is the same spelling and now runs" \
    sh -c "[ \"\$(docker exec ${CNAME_PREFIX}gr php /tmp/lex.php 2>&1)\" = '$want' ]"
docker rm -f "${CNAME_PREFIX}gr" >/dev/null

echo "== cross-container: same SCRAMBLE_SEED, different SCRAMBLE_GRAMMAR_SEED =="
start grA $((PORT_BASE + 1)) -e SCRAMBLE_SEED=cross-lex -e SCRAMBLE_GRAMMAR=true -e SCRAMBLE_GRAMMAR_SEED=xa "$IMG" sleep infinity
start grB $((PORT_BASE + 2)) -e SCRAMBLE_SEED=cross-lex -e SCRAMBLE_GRAMMAR=true -e SCRAMBLE_GRAMMAR_SEED=xb "$IMG" sleep infinity
for c in grA grB; do
    for _ in $(seq 1 240); do
        docker logs "${CNAME_PREFIX}$c" 2>&1 | grep -q 'Apache document root' && break
        [ "$(docker inspect -f '{{.State.Running}}' "${CNAME_PREFIX}$c")" = true ] || { docker logs "${CNAME_PREFIX}$c" | tail; break; }
        sleep 0.5
    done
done
x() { docker exec -i "${CNAME_PREFIX}$1" sh -c "$2" 2>&1; }
lex() { x "$1" "grep -v '\"@grammar\\.' $MAP | md5sum | cut -c1-12"; }
gra() { x "$1" "grep '\"@grammar\\.' $MAP | md5sum | cut -c1-12"; }
check "A and B: same lexical dialect ($(lex grA) = $(lex grB))" [ "$(lex grA)" = "$(lex grB)" ]
check "A and B: different grammars ($(gra grA) != $(gra grB))" [ "$(gra grA)" != "$(gra grB)" ]
check "A logs that its grammar is scrambled" sh -c "docker logs ${CNAME_PREFIX}grA 2>&1 | grep -q 'grammar: scrambled'"
check "the grammar choice is not in the container log" sh -c "! docker logs ${CNAME_PREFIX}grA 2>&1 | grep -qE '\[grammar\]|@grammar|[a-z]+=K[A-Z]'"
xf() { printf '%s\n' "$PROG" | x "$1" "cat > /tmp/p.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/p.php /tmp/p.d.php $MAP >/dev/null && cat /tmp/p.d.php"; }
run() { printf '%s' "$2" | x "$1" 'cat > /tmp/q.php && php /tmp/q.php'; }
pA="$(xf grA)"; pB="$(xf grB)"
check "A's code runs in A" [ "$(run grA "$pA")" = "$want" ]
check "B's code runs in B" [ "$(run grB "$pB")" = "$want" ]
cross() { # label container code
    local r; r="$(run "$2" "$3")"
    if grep -q 'grammar-probe' <<<"$r"; then fail "$1: EXECUTED"
    else check "$1: rejected ($(grep -o 'Parse error: [^/]*' <<<"$r" | head -1))" grep -q 'Parse error' <<<"$r"; fi
}
cross "A's code in B" grB "$pA"
cross "B's code in A" grA "$pB"
finish
