#!/usr/bin/env bash
# CLI validation of the dialect: for every toy program, output under the
# scrambled dialect must be byte-identical to vanilla PHP; the ORIGINAL source
# must be rejected by the scrambled interpreter (the dialect is enforced); a
# vanilla payload executes under vanilla php (control) and is rejected under
# the scrambled one. Runs inside the image (entrypoint default: scrambling ON,
# so `php` is the scrambled CLI and `php.vanilla` the upstream one).
#
#   IMG=<image> engine/tests/validate.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
TOY="$ENGINE_DIR/toy"
# One container for every check: the entrypoint sets up its dialect (per
# container by default) once, then each check runs in it with docker exec.
start val "$PORT_BASE" -v "$TOY:/toy:ro" "$IMG" sleep infinity
for _ in $(seq 1 240); do
    # the entrypoint's last log line in scrambled mode: setup complete
    docker logs "${CNAME_PREFIX}val" 2>&1 | grep -q 'Apache document root' && break
    [ "$(docker inspect -f '{{.State.Running}}' "${CNAME_PREFIX}val")" = true ] || { docker logs "${CNAME_PREFIX}val"; exit 1; }
    sleep 0.5
done
run() { docker exec -i "${CNAME_PREFIX}val" "$@" 2>&1; }

echo "== token map sample =="
run sh -c 'head -c 400 /var/lib/encrypted-execution/token-map.json; echo'

for f in "$TOY"/*.php; do
    name="$(basename "$f")"
    golden="$(run php.vanilla "/toy/$name")"
    scrambled="$(run sh -c 'php.vanilla /usr/local/bin/ee-transform.php "/toy/'"$name"'" /tmp/out.php /var/lib/encrypted-execution/token-map.json >/dev/null && php /tmp/out.php')"
    if [ "$golden" = "$scrambled" ] && [ -n "$golden" ]; then
        pass "$name: scrambled output byte-identical to vanilla"
    else
        fail "$name"; echo "----- golden -----"; printf '%s\n' "$golden"; echo "----- scrambled -----"; printf '%s\n' "$scrambled"
    fi
    lint="$(run php -l "/toy/$name")"
    if grep -q 'No syntax errors' <<<"$lint"; then
        fail "original $name still lints under scrambled php (dialect not enforced)"
    else
        pass "original $name rejected by scrambled php (dialect enforced)"
    fi
done

inj_vanilla="$(printf '%s' "$PAYLOAD" | run sh -c 'cat > /tmp/evil.php; php.vanilla /tmp/evil.php')"
inj_scrambled="$(printf '%s' "$PAYLOAD" | run sh -c 'cat > /tmp/evil.php; php /tmp/evil.php')"
if grep -q "$MARKER" <<<"$inj_vanilla"; then pass "control: injected payload executes under vanilla php"
else fail "control: payload did not execute under vanilla php: $inj_vanilla"; fi
if grep -q "$MARKER" <<<"$inj_scrambled"; then fail "INJECTION EXECUTED under scrambled php"
elif ! grep -q "Parse error" <<<"$inj_scrambled"; then fail "no parse error from scrambled php (did it run?): $inj_scrambled"
else pass "injected payload rejected under scrambled php: $(grep -m1 'Parse error' <<<"$inj_scrambled")"; fi
finish
