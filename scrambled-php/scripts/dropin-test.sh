#!/usr/bin/env bash
# End-to-end drop-in test: the same mounted app, served (a) unscrambled and
# (b) scrambled, must return identical HTTP responses; and the mounted source
# must never be mutated.
set -uo pipefail
cd "$(dirname "$0")/.."

FACTORS="${1:-all}"
SEED="${2:-demo1}"
IMG="scrambled-php:dropin"
APP="$PWD/toy/webapp"

echo "== build dropin image (factors=$FACTORS, seed=$SEED) =="
build_args=(--build-arg "SCRAMBLE_FACTORS=$FACTORS")
[ -n "$SEED" ] && build_args+=(--build-arg "SCRAMBLE_SEED=$SEED")
docker build -f docker/Dockerfile --target dropin "${build_args[@]}" -t "$IMG" . || exit 1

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

after="$(find "$APP" -type f -exec shasum {} \; | sort)"

echo; echo "== results =="
rc=0
if [ "$out_off" = "$out_on" ] && [ -n "$out_on" ]; then
    echo "PASS  scrambled HTTP response byte-identical to unscrambled"
else
    echo "FAIL  responses differ"; rc=1
fi
if [ "$before" = "$after" ]; then
    echo "PASS  mounted source unmodified (deep-copy isolation held)"
else
    echo "FAIL  mounted source was mutated!"; rc=1
fi
exit $rc
