#!/usr/bin/env bash
# Drop-in HTTP test, through Apache (mod_php) as served by the image's default
# command: the same mounted app served (a) unscrambled and (b) scrambled must
# give byte-identical HTTP responses; injected vanilla PHP must execute when
# scrambling is off (control) and be rejected when it is on (default); the
# mounted source must never be modified.
#
#   IMG=ghcr.io/encrypted-execution/php:8.5-apache engine/tests/dropin-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/webapp"
P=$PORT_BASE

before="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"

fetch() { curl -sS -D "$2" "http://127.0.0.1:$1/index.php" 2>&1; }

echo "== mode OFF (vanilla mod_php serves the mount directly) =="
start off $((P+0)) -e SCRAMBLE_ON_START=false -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+0)) index.php off
out_off="$(fetch $((P+0)) /tmp/hdr_off.$$)"; printf '%s\n' "$out_off"
logs_off="$(logs off)"

echo; echo "== mode ON (explicit SCRAMBLE_ON_START=true) =="
start on $((P+1)) -e SCRAMBLE_ON_START=true "${SHOW_ERRORS[@]}" -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+1)) index.php on
out_on="$(fetch $((P+1)) /tmp/hdr_on.$$)"; printf '%s\n' "$out_on"
grep '^\[encrypted-execution\]' <<<"$(logs on)" | sed 's/^/    [log] /'

echo; echo "== injection control: scrambling OFF serves an attacker-dropped vanilla file =="
CTRL_APP="$(mktemp -d)"; cp -a "$APP/." "$CTRL_APP/"; printf '%s\n' "$PAYLOAD" > "$CTRL_APP/evil.php"; chmod -R a+rX "$CTRL_APP"
start injoff $((P+2)) -e SCRAMBLE_ON_START=false -v "$CTRL_APP:/var/www/html:ro" "$IMG"
wait_http $((P+2)) index.php injoff
inj_off="$(curl -sS "http://127.0.0.1:$((P+2))/evil.php" 2>&1)"
rm -rf "$CTRL_APP"
echo "    response: $(printf '%s' "$inj_off" | head -c 200)"

echo; echo "== injection attack: DEFAULT mode (no SCRAMBLE_ON_START), vanilla file dropped into the served docroot =="
start injon $((P+3)) "${SHOW_ERRORS[@]}" -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+3)) index.php injon
printf '%s\n' "$PAYLOAD" | docker exec -i "${CNAME_PREFIX}injon" sh -c 'cat > /var/www/scrambled/evil.php'
inj_on="$(curl -sS "http://127.0.0.1:$((P+3))/evil.php" 2>&1)"
legit_on="$(curl -sS "http://127.0.0.1:$((P+3))/index.php" 2>&1)"
logs_default="$(logs injon)"
if docker exec "${CNAME_PREFIX}injon" cmp -s /var/www/html/index.php /var/www/scrambled/index.php; then
    served_transformed=no; else served_transformed=yes; fi
mod_scrambled="$(docker exec "${CNAME_PREFIX}injon" sh -c 'cmp -s /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.scrambled && echo yes || echo no')"
echo "    response: $(printf '%s' "$inj_on" | head -c 200)"

after="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"

echo; echo "== results =="
if [ "$out_off" = "$out_on" ] && grep -q 'answer => 42' <<<"$out_on"; then
    pass "scrambled HTTP response byte-identical to unscrambled (and the app ran)"
else fail "responses differ or the app did not run"; fi
if grep -qiE 'Parse error|Fatal error' <<<"$out_on"; then fail "scrambled app response contains a PHP error"; fi
if grep -qi '^Server: Apache' /tmp/hdr_on.$$ && grep -qi '^Server: Apache' /tmp/hdr_off.$$; then
    pass "both modes are served by Apache (Server: $(grep -i '^Server:' /tmp/hdr_on.$$ | cut -d' ' -f2- | tr -d '\r'))"
else fail "response not served by Apache"; fi
rm -f /tmp/hdr_on.$$ /tmp/hdr_off.$$
if grep -q "$MARKER" <<<"$inj_off"; then
    pass "control: injected vanilla PHP executes when scrambling is OFF (test can detect injection)"
else fail "control: injected payload did not execute even unscrambled; injection test not meaningful"; fi
if grep -q "$MARKER" <<<"$inj_on"; then fail "INJECTION EXECUTED under scrambled PHP"
elif ! grep -q "Parse error" <<<"$inj_on"; then fail "injected file not rejected by the scrambled parser (no Parse error)"
else pass "injected vanilla PHP rejected under scrambled mod_php: $(grep -o 'Parse error[^<]*' <<<"$inj_on" | head -1)"; fi
if grep -q "scrambling ENABLED" <<<"$logs_default" && [ "$served_transformed" = yes ] && [ "$mod_scrambled" = yes ]; then
    pass "default (SCRAMBLE_ON_START unset) is scrambling ON: scrambled libphp.so loaded, served source transformed"
else fail "default mode is not scrambled (log/transformed=$served_transformed/module=$mod_scrambled)"; fi
if grep -q "WARNING: scrambling DISABLED" <<<"$logs_off"; then pass "SCRAMBLE_ON_START=false logs a loud warning"
else fail "SCRAMBLE_ON_START=false did not log the warning"; fi
if [ "$legit_on" = "$out_on" ]; then pass "legit scrambled app still serves correctly alongside the rejected injection"
else fail "legit app response changed after injection attempt"; fi
if [ "$before" = "$after" ]; then pass "mounted source unmodified (deep-copy isolation held)"
else fail "mounted source was mutated!"; fi
finish
