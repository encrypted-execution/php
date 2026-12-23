# shellcheck shell=bash
# Shared helpers for the image tests (sourced). Tests take an already-built
# image: IMG=<tag> (required). Containers are named ${CNAME_PREFIX}<name> and
# published on host ports PORT_BASE.. so parallel runs don't collide.
IMG="${IMG:?set IMG to the image under test}"
CNAME_PREFIX="${CNAME_PREFIX:-php85-}"
PORT_BASE="${PORT_BASE:-18700}"
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_started=()
cleanup_containers() { for c in "${_started[@]:-}"; do [ -n "$c" ] && docker rm -f "$c" >/dev/null 2>&1; done; return 0; }
trap cleanup_containers EXIT

# With a scrambled grammar the entrypoint turns display_errors off (errors are
# logged only: a visible syntax error is a grammar oracle). Tests that compare
# error output in response bodies with unscrambled PHP start their scrambled
# containers with "${SHOW_ERRORS[@]}" (EE_DISPLAY_ERRORS=on on such images);
# grammar-errors-test.sh checks the Off default itself.
SHOW_ERRORS=()
if docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMG" 2>/dev/null \
        | grep -qE '^SCRAMBLE_GRAMMAR=(1|true|TRUE|True|yes|YES|Yes|on|ON|On)$'; then
    SHOW_ERRORS=(-e EE_DISPLAY_ERRORS=on)
fi

PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }
check() { # description command...
    local d="$1"; shift
    if "$@"; then pass "$d"; else fail "$d"; fi
}
finish() { echo; echo "RESULT: $PASS passed, $FAIL failed ($(basename "$0"))"; [ "$FAIL" -eq 0 ]; }

# start NAME PORT [docker-run args...] -- starts detached, records for cleanup
start() {
    local name="$CNAME_PREFIX$1" port="$2"; shift 2
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker run -d --name "$name" -p "127.0.0.1:$port:80" "$@" >/dev/null
    _started+=("$name")
}
# wait until http://127.0.0.1:PORT/PATH answers (any status), or the container died
wait_http() { # port [path] [name]
    local i
    for i in $(seq 1 240); do
        if curl -s -o /dev/null "http://127.0.0.1:$1/${2:-}"; then return 0; fi
        if [ -n "${3:-}" ] && [ "$(docker inspect -f '{{.State.Running}}' "$CNAME_PREFIX$3" 2>/dev/null)" != true ]; then return 1; fi
        sleep 0.5
    done
    return 1
}
logs() { docker logs "$CNAME_PREFIX$1" 2>&1; }

# The injection payload never contains the literal marker, so the marker only
# appears if PHP actually EXECUTED the injected code (not if source is echoed).
PAYLOAD='<?php echo "INJ" . "ECTED";'
MARKER='INJECTED'
