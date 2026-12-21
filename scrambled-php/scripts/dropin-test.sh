#!/usr/bin/env bash
# End-to-end drop-in test: the same mounted app, served (a) unscrambled and
# (b) scrambled, must return identical HTTP responses; and the mounted source
# must never be mutated. Also checks that scrambling is ON by default (no
# SCRAMBLE_ON_START given) and that turning it off logs a loud warning.
#
# Usage: scripts/dropin-test.sh [factors] [seed]
#   IMG=<tag>     image tag to build/test (default scrambled-php:dropin)
#   SKIP_BUILD=1  test an already-built IMG instead of building it
set -uo pipefail
cd "$(dirname "$0")/.."

FACTORS="${1:-all}"
SEED="${2:-demo1}"
IMG="${IMG:-scrambled-php:dropin}"
APP="$PWD/toy/webapp"

echo "== build dropin image (factors=$FACTORS, seed=$SEED) =="
build_args=(--build-arg "SCRAMBLE_FACTORS=$FACTORS")
[ -n "$SEED" ] && build_args+=(--build-arg "SCRAMBLE_SEED=$SEED")
if [ "${SKIP_BUILD:-}" = "1" ]; then
    echo "SKIP_BUILD=1: testing existing image $IMG"
    docker image inspect "$IMG" >/dev/null || exit 1
else
    docker build -f docker/Dockerfile --target dropin "${build_args[@]}" -t "$IMG" . || exit 1
fi

# checksum of the mounted source, to prove it is never modified
before="$(find "$APP" -type f -exec shasum {} \; | sort)"

run_and_curl() {
    local mode="$1" cname="$2" hostport="$3"
    docker run -d --rm --name "$cname" -e "SCRAMBLE_ON_START=$mode" \
        -v "$APP:/var/www/html:ro" -p "$hostport:80" "$IMG" >/dev/null
    # wait for readiness
    for _ in $(seq 1 50); do
        if curl -fsS "http://localhost:$hostport/index.php" >/dev/null 2>&1; then break; fi
        sleep 0.3
    done
    local body; body="$(curl -fsS "http://localhost:$hostport/index.php" 2>&1)"
    echo "$body"
    docker logs "$cname" 2>&1 | sed 's/^/    [log] /' | grep -E 'scrambled-php' >&2 || true
    docker stop "$cname" >/dev/null 2>&1 || true
}

echo; echo "== mode OFF (served directly, vanilla php) =="
out_off="$(run_and_curl false eephp_off 18080)"
printf '%s\n' "$out_off"

echo; echo "== mode ON (deep-copied, scrambled, scrambled php) =="
out_on="$(run_and_curl true eephp_on 18081)"
printf '%s\n' "$out_on"

# ---- injection tests -------------------------------------------------------
# The payload never contains the literal marker, so it only appears if PHP
# actually EXECUTED the injected code (not if the source is echoed back).
PAYLOAD='<?php echo "INJ" . "ECTED";'
MARKER='INJECTED'

wait_ready() {
    for _ in $(seq 1 50); do
        curl -fsS "http://localhost:$1/index.php" >/dev/null 2>&1 && return 0
        sleep 0.3
    done
    return 1
}

echo; echo "== injection control: mode OFF serves an attacker-dropped vanilla file =="
CTRL_APP="$(mktemp -d)"; cp -a "$APP/." "$CTRL_APP/"; printf '%s\n' "$PAYLOAD" > "$CTRL_APP/evil.php"
docker run -d --rm --name eephp_inj_off -e SCRAMBLE_ON_START=false \
    -v "$CTRL_APP:/var/www/html:ro" -p 18082:80 "$IMG" >/dev/null
wait_ready 18082
inj_off="$(curl -sS http://localhost:18082/evil.php 2>&1)"
logs_off="$(docker logs eephp_inj_off 2>&1)"
docker stop eephp_inj_off >/dev/null 2>&1 || true
rm -rf "$CTRL_APP"
echo "    response: $(printf '%s' "$inj_off" | head -c 200)"

echo; echo "== injection attack: DEFAULT mode (no SCRAMBLE_ON_START), vanilla file dropped into the served docroot =="
docker run -d --rm --name eephp_inj_on \
    -v "$APP:/var/www/html:ro" -p 18083:80 "$IMG" >/dev/null
wait_ready 18083
printf '%s\n' "$PAYLOAD" | docker exec -i eephp_inj_on sh -c 'cat > /var/www/scrambled/evil.php'
inj_on="$(curl -sS http://localhost:18083/evil.php 2>&1)"
# the legit app must still work right next to the rejected injection
legit_on="$(curl -fsS http://localhost:18083/index.php 2>&1)"
logs_default="$(docker logs eephp_inj_on 2>&1)"
# the served copy must be the transformed dialect, not the mounted original
if docker exec eephp_inj_on cmp -s /var/www/html/index.php /var/www/scrambled/index.php; then
    served_transformed=no
else
    served_transformed=yes
fi
docker stop eephp_inj_on >/dev/null 2>&1 || true
echo "    response: $(printf '%s' "$inj_on" | head -c 200)"

after="$(find "$APP" -type f -exec shasum {} \; | sort)"

echo; echo "== results =="
rc=0
if [ "$out_off" = "$out_on" ] && [ -n "$out_on" ]; then
    echo "PASS  scrambled HTTP response byte-identical to unscrambled"
else
    echo "FAIL  responses differ"; rc=1
fi
if grep -qiE 'Parse error|Fatal error' <<<"$out_on"; then
    echo "FAIL  scrambled app response contains a PHP error"; rc=1
fi
if grep -q "$MARKER" <<<"$inj_off"; then
    echo "PASS  control: injected vanilla PHP executes when scrambling is OFF (test can detect injection)"
else
    echo "FAIL  control: injected payload did not execute even unscrambled — injection test is not meaningful"; rc=1
fi
if grep -q "$MARKER" <<<"$inj_on"; then
    echo "FAIL  INJECTION EXECUTED under scrambled PHP"; rc=1
elif ! grep -q "Parse error" <<<"$inj_on"; then
    # marker absence alone could mean the request never reached PHP
    echo "FAIL  injected file not rejected by scrambled parser (no Parse error)"; rc=1
else
    echo "PASS  injected vanilla PHP rejected under scrambled PHP"
fi
if grep -q "scrambling ENABLED" <<<"$logs_default" && [ "$served_transformed" = yes ]; then
    echo "PASS  default (SCRAMBLE_ON_START unset) is scrambling ON; served source is transformed"
else
    echo "FAIL  default mode is not scrambled (log ENABLED / transformed=$served_transformed)"; rc=1
fi
if grep -q "WARNING: scrambling DISABLED" <<<"$logs_off"; then
    echo "PASS  SCRAMBLE_ON_START=false logs a loud warning"
else
    echo "FAIL  SCRAMBLE_ON_START=false did not log the warning"; rc=1
fi
if [ "$legit_on" = "$out_on" ]; then
    echo "PASS  legit scrambled app still serves correctly alongside rejected injection"
else
    echo "FAIL  legit app response changed after injection attempt"; rc=1
fi
if [ "$before" = "$after" ]; then
    echo "PASS  mounted source unmodified (deep-copy isolation held)"
else
    echo "FAIL  mounted source was mutated!"; rc=1
fi
exit $rc
