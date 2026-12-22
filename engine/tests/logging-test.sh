#!/usr/bin/env bash
# Blocked injections are logged: the image enables log_errors
# (/usr/local/etc/php/conf.d/encrypted-execution-logging.ini; upstream ships no
# php.ini, so it is off there), so the Parse error that rejects injected vanilla
# PHP reaches Apache's error log, i.e. `docker logs`, and not only the client.
#
#   detection  default container (scrambling on, SCRAMBLE_OPEN_TAG off): a
#              vanilla file dropped into the served docroot does not run, and
#              `docker logs` has "[php:error] ... [client ...] PHP Parse error:
#              ... evil.php"
#   control    the same container with log_errors=Off in a later conf.d file:
#              the same probe leaves no such line (the check can fail)
#   quiet      container start-up (dialect build, self-check, transforms) logs
#              no PHP error/warning lines
#   CLI        the CLI keeps upstream's display (stdout) and logs to stderr
#
#   IMG=ghcr.io/encrypted-execution/php:8.5-apache engine/tests/logging-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
P=$PORT_BASE
LOG_OFF="$(mktemp)"; printf 'log_errors = Off\n' > "$LOG_OFF"; chmod a+r "$LOG_OFF"
LINE='\[php:error\] .*\[client [^]]*\] PHP Parse error: .* in /var/www/scrambled/evil.php on line 1'

probe() { # name port -> body; leaves the request in the container's log
    printf '%s\n' "$PAYLOAD" | docker exec -i "$CNAME_PREFIX$1" sh -c 'cat > /var/www/scrambled/evil.php'
    curl -s "http://127.0.0.1:$2/evil.php"
    sleep 1
}

echo "== default image: log_errors from the image's conf.d =="
start on $((P+0)) "$IMG"
wait_http $((P+0)) "" on
startup_on="$(logs on)"
body_on="$(probe on $((P+0)))"
log_on="$(logs on)"
ini="$(docker exec "${CNAME_PREFIX}on" sh -c 'php -i 2>/dev/null | grep -E "^(log_errors|display_errors) "')"
echo "    $(grep -m1 -E "$LINE" <<<"$log_on")"

echo; echo "== control: log_errors=Off in a later conf.d file =="
start off $((P+1)) -v "$LOG_OFF:/usr/local/etc/php/conf.d/zz-log-off.ini:ro" "$IMG"
wait_http $((P+1)) "" off
body_off="$(probe off $((P+1)))"
log_off="$(logs off)"
rm -f "$LOG_OFF"

echo; echo "== CLI (scrambled) =="
cli_out="$(printf '%s\n' "$PAYLOAD" | docker exec -i "${CNAME_PREFIX}on" sh -c 'cat > /tmp/evil.php; php /tmp/evil.php 2>/dev/null')"
cli_err="$(docker exec "${CNAME_PREFIX}on" sh -c 'php /tmp/evil.php 2>&1 >/dev/null')"
echo "    stdout: $(head -2 <<<"$cli_out" | tr '\n' ' ')"
echo "    stderr: $cli_err"

echo; echo "== results =="
if grep -q '^log_errors => On' <<<"$ini" && grep -q '^display_errors => STDOUT' <<<"$ini"; then
    pass "image: log_errors On from conf.d, display_errors unchanged (upstream default)"
else fail "image ini: $ini"; fi
if grep -q 'Parse error' <<<"$body_on" && ! grep -q "$MARKER" <<<"$body_on" && grep -qE "$LINE" <<<"$log_on"; then
    pass "a dropped vanilla file is rejected AND its Parse error is in docker logs (Apache error log, with the client address)"
else fail "no Parse error line for the dropped file in docker logs: $(grep -m1 'Parse error' <<<"$log_on")"; fi
if grep -q 'Parse error' <<<"$body_off" && ! grep -q "$MARKER" <<<"$body_off" && ! grep -qE 'PHP Parse error' <<<"$log_off"; then
    pass "control: with log_errors=Off the same rejected probe leaves no log line (the check can fail)"
else fail "control: log_errors=Off still logged, or the probe misbehaved"; fi
if ! grep -E '^PHP |\] PHP ' <<<"$startup_on" | grep -q .; then
    pass "start-up (dialect build, self-check, transforms) logs no PHP errors or warnings"
else fail "start-up logged PHP messages:"; grep -E '^PHP |\] PHP ' <<<"$startup_on" | head -5; fi
if grep -q '^Parse error: ' <<<"$cli_out" && grep -q '^PHP Parse error: ' <<<"$cli_err" && ! grep -q "$MARKER" <<<"$cli_out"; then
    pass "CLI: display on stdout as upstream, the log line on stderr"
else fail "CLI: stdout=$cli_out stderr=$cli_err"; fi
finish
