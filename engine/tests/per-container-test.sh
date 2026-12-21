#!/usr/bin/env bash
# Per-container dialect (SCRAMBLE_DIALECT=per-container, the default):
#   * two containers from the SAME image get DIFFERENT dialects (token maps,
#     transformed source, transformed PEAR), and both differ from the baked one
#   * both serve the app correctly (success)
#   * a payload transformed for container A EXECUTES in A (control: it is valid
#     A-dialect code) and is REJECTED by B, and vice versa
#   * vanilla injection is rejected by both
#   * `docker restart` keeps the container's dialect; read-only mount untouched
#   * PEAR works in each container, in that container's dialect
#   * SCRAMBLE_SEED at run time gives the same dialect to every container that
#     sets it (replicas); SCRAMBLE_DIALECT=baked uses the image's dialect
#   * a failed rebuild stops the container: it never serves the baked or the
#     vanilla interpreter instead
# Prints the measured rebuild and start times.
#
#   IMG=<image> engine/tests/per-container-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/demo-app"
P=$((PORT_BASE + 30))
MAP=/var/lib/encrypted-execution/token-map.json
PHP_VERSION="$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMG" | sed -n 's/^PHP_VERSION=//p')"
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.1f' % (time.time() - $1))"; }
x() { docker exec "${CNAME_PREFIX}$1" sh -c "$2" 2>&1; }
before="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"

echo "== start containers A and B from the same image (default: per-container dialect) =="
declare -A port=([pcA]=$P [pcB]=$((P+1)))
for c in pcA pcB; do
    t=$(now)
    start $c "${port[$c]}" -v "$APP:/var/www/html:ro" "$IMG"
    wait_http "${port[$c]}" "" $c
    echo "  $c: start -> first HTTP response $(since "$t")s; $(logs $c | grep -o 'per-container dialect built in.*')"
done

echo; echo "== results =="
for c in pcA pcB; do
    body="$(curl -s "http://127.0.0.1:${port[$c]}/")"
    if grep -qF "$PHP_VERSION" <<<"$body" && ! grep -qiE 'Parse error|Fatal error|Warning:' <<<"$body"; then
        pass "$c serves the demo app under its own dialect"
    else fail "$c: app broken: $(grep -iE 'error|warning' <<<"$body" | head -2)"; fi
    check "$c rebuilt its interpreter at start" grep -q 'per-container dialect built in' <<<"$(logs $c)"
done
mapA="$(x pcA "sha256sum $MAP | cut -d' ' -f1")"; mapB="$(x pcB "sha256sum $MAP | cut -d' ' -f1")"
check "A and B have different token maps (${mapA:0:12} vs ${mapB:0:12})" test -n "$mapA" -a "$mapA" != "$mapB"
idxA="$(x pcA 'cat /var/www/scrambled/index.php')"; idxB="$(x pcB 'cat /var/www/scrambled/index.php')"
check "A and B serve differently transformed source" [ "$idxA" != "$idxB" ]
check "A and B transformed PEAR differently (pearcmd.php)" [ "$(x pcA 'sha256sum /usr/local/lib/php/pearcmd.php | cut -c1-64')" != "$(x pcB 'sha256sum /usr/local/lib/php/pearcmd.php | cut -c1-64')" ]
diffkw="$(docker exec -i "${CNAME_PREFIX}pcA" php.vanilla -r '
    $a = json_decode(file_get_contents("php://stdin"), true); $b = json_decode(file_get_contents($argv[1]), true);
    $n = 0; foreach ($a as $k => $v) if (($b[$k] ?? null) !== $v) $n++; echo $n, "/", count($a);' "$MAP" < <(docker exec "${CNAME_PREFIX}pcB" cat "$MAP") 2>&1)"
echo "      lexemes that differ between A and B: $diffkw"

# baked dialect, for comparison
start pcK $((P+2)) -e SCRAMBLE_DIALECT=baked -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+2)) "" pcK
mapK="$(x pcK "sha256sum $MAP | cut -d' ' -f1")"
check "SCRAMBLE_DIALECT=baked uses the image's dialect, without a rebuild" sh -c "[ '$mapK' != '$mapA' ] && [ '$mapK' != '$mapB' ] && ! docker logs ${CNAME_PREFIX}pcK 2>&1 | grep -q 'built in' && docker logs ${CNAME_PREFIX}pcK 2>&1 | grep -q 'baked dialect'"
docker rm -f "${CNAME_PREFIX}pcK" >/dev/null

# cross-dialect injection: transform the payload with each container's own map
xform() { printf '%s\n' "$PAYLOAD" | docker exec -i "${CNAME_PREFIX}$1" sh -c "cat > /tmp/p.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/p.php /tmp/p.d.php $MAP >/dev/null && cat /tmp/p.d.php"; }
drop() { printf '%s' "$2" | docker exec -i "${CNAME_PREFIX}$1" sh -c "cat > /var/www/scrambled/$3"; curl -s "http://127.0.0.1:${port[$1]}/$3"; }
payA="$(xform pcA)"; payB="$(xform pcB)"
echo "      payload for A: $(head -c 80 <<<"$payA" | tr '\n' ' ')"
echo "      payload for B: $(head -c 80 <<<"$payB" | tr '\n' ' ')"
cross() { # label container payload file
    local r; r="$(drop "$2" "$3" "$4")"
    if grep -q "$MARKER" <<<"$r"; then fail "$1: payload EXECUTED"
    elif grep -q 'Parse error' <<<"$r"; then pass "$1: rejected (Parse error)"
    else fail "$1: not rejected by the parser: $(head -c 200 <<<"$r")"; fi
}
own() { # label container payload file
    local r; r="$(drop "$2" "$3" "$4")"
    check "$1" grep -q "$MARKER" <<<"$r"
}
own   "control: A's payload executes in A (valid A-dialect code)" pcA "$payA" ownA.php
own   "control: B's payload executes in B (valid B-dialect code)" pcB "$payB" ownB.php
cross "A's payload dropped into B" pcB "$payA" fromA.php
cross "B's payload dropped into A" pcA "$payB" fromB.php
cross "vanilla payload dropped into A" pcA "$PAYLOAD" vanA.php
cross "vanilla payload dropped into B" pcB "$PAYLOAD" vanB.php

# PEAR in each container's own dialect
for c in pcA pcB; do
    out="$(x $c 'pear version && pear list')"
    check "$c: pear version + pear list work in its dialect" sh -c "grep -q 'PEAR Version:' <<'X'
$out
X
grep -qE '^PEAR +[0-9]' <<'X'
$out
X"
done

echo; echo "== docker restart A =="
t=$(now); docker restart "${CNAME_PREFIX}pcA" >/dev/null; wait_http "$P" "" pcA
echo "  pcA: restart -> first HTTP response $(since "$t")s"
check "restart keeps A's dialect" [ "$(x pcA "sha256sum $MAP | cut -d' ' -f1")" = "$mapA" ]
check "restart did not rebuild (reused the container's dialect)" grep -q 'reusing this container' <<<"$(logs pcA)"
own   "after restart: A's payload still executes in A" pcA "$payA" ownA2.php
cross "after restart: B's payload still rejected by A" pcA "$payB" fromB2.php
check "after restart: app still serves" sh -c "curl -s http://127.0.0.1:$P/ | grep -qF '$PHP_VERSION'"
docker rm -f "${CNAME_PREFIX}pcA" "${CNAME_PREFIX}pcB" >/dev/null
after="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"
check "read-only mounted source unmodified" [ "$before" = "$after" ]

echo; echo "== SCRAMBLE_SEED at run time (replicas share a dialect) =="
start pcS1 $((P+3)) -e SCRAMBLE_SEED=replica-test-seed -v "$APP:/var/www/html:ro" "$IMG"
start pcS2 $((P+4)) -e SCRAMBLE_SEED=replica-test-seed -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+3)) "" pcS1; wait_http $((P+4)) "" pcS2
s1="$(x pcS1 "sha256sum $MAP | cut -d' ' -f1")"; s2="$(x pcS2 "sha256sum $MAP | cut -d' ' -f1")"
check "same SCRAMBLE_SEED -> same dialect in both containers, different from A" sh -c "[ -n '$s1' ] && [ '$s1' = '$s2' ] && [ '$s1' != '$mapA' ]"
check "seeded containers serve the app" sh -c "curl -s http://127.0.0.1:$((P+3))/ | grep -qF '$PHP_VERSION'"
docker rm -f "${CNAME_PREFIX}pcS1" "${CNAME_PREFIX}pcS2" >/dev/null

echo; echo "== fail closed: the per-container rebuild fails =="
EMPTY="$(mktemp)"; chmod a+r "$EMPTY"
start pcF $((P+5)) -v "$EMPTY:/usr/local/src/encrypted-execution/php/Zend/zend_language_scanner.l.orig:ro" -v "$APP:/var/www/html:ro" "$IMG"
for _ in $(seq 1 120); do [ "$(docker inspect -f '{{.State.Running}}' "${CNAME_PREFIX}pcF")" = false ] && break; sleep 0.5; done
st="$(docker inspect -f '{{.State.Running}} {{.State.ExitCode}}' "${CNAME_PREFIX}pcF")"
lg="$(logs pcF)"
if [ "${st%% *}" = false ] && [ "${st#* }" != 0 ] && grep -q 'per-container dialect build failed' <<<"$lg" \
    && grep -q 'refusing to start (fail closed)' <<<"$lg" && ! grep -q 'scrambled interpreter active' <<<"$lg" \
    && ! curl -s -o /dev/null "http://127.0.0.1:$((P+5))/"; then
    pass "failed rebuild: container exits ($st) without serving the baked or vanilla interpreter"
else
    fail "failed rebuild: state=$st; $(grep -m3 -E 'FATAL|active|build:' <<<"$lg")"
fi
docker rm -f "${CNAME_PREFIX}pcF" >/dev/null; rm -f "$EMPTY"
finish
