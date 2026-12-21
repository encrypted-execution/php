#!/usr/bin/env bash
# Full Apache / HTTP / PEAR suite for ghcr.io/encrypted-execution/php:<v>-apache.
#
#   1. scrambling OFF: upstream behaviour (HTTP 200, PHP version, injection
#      control executes, PEAR works)
#   2. scrambling ON (default): demo app (sessions, POST, inline HTML, close
#      tags) runs under the scrambled mod_php; vanilla `php -r` rejected;
#      injected vanilla file rejected next to the working app; PEAR/pecl work
#      under the dialect; the scrambled libphp.so is the module Apache loaded;
#      the read-only mount is untouched; `docker restart` keeps it all true
#   3. derived image, upstream style: `docker-php-ext-install` + the documented
#      APACHE_DOCUMENT_ROOT recipe; the extension and the remapped docroot work
#      under scrambling
#   4. fail closed: a token map that does not match the interpreter, a vanilla
#      CLI or a vanilla Apache module in place of the scrambled build: each
#      stops the container before Apache starts
#   5. transition alias: CMD `serve` (old scrambled-php image) starts Apache
#
#   IMG=<image> engine/tests/apache-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/demo-app"
P=$((PORT_BASE + 10))
PHP_VERSION="$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMG" | sed -n 's/^PHP_VERSION=//p')"
PHP_MINOR="${PHP_VERSION%.*}"
echo "image $IMG: PHP $PHP_VERSION"

check_pear() { # container -> 0 if `pear version` and `pear list` work
    local out
    out="$(docker exec "$1" pear version 2>&1)" || { echo "pear version failed: $(head -3 <<<"$out")"; return 1; }
    grep -q "PEAR Version:" <<<"$out" && ! grep -qiE "Parse error|Fatal error" <<<"$out" || { echo "pear version: $(head -3 <<<"$out")"; return 1; }
    out="$(docker exec "$1" pear list 2>&1)" || { echo "pear list failed: $(head -3 <<<"$out")"; return 1; }
    grep -q "INSTALLED PACKAGES" <<<"$out" && grep -qE "^PEAR +[0-9]" <<<"$out" && ! grep -qiE "Parse error|Fatal error" <<<"$out" || { echo "pear list: $(head -3 <<<"$out")"; return 1; }
}
before="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"
WAPP="$(mktemp -d)"; cp -a "$APP/." "$WAPP/"; chmod -R a+rwX "$WAPP"

# ---------------------------------------------------------------------------
echo; echo "== [1] scrambling OFF =="
start t1 $P -e SCRAMBLE_ON_START=false -v "$WAPP:/var/www/html" "$IMG"
wait_http $P "" t1
C="${CNAME_PREFIX}t1"
code="$(curl -s -o /tmp/b1.$$ -w '%{http_code}' "http://127.0.0.1:$P/")"
check "OFF: demo app HTTP 200 with PHP output" sh -c "[ '$code' = 200 ] && grep -q 'PHP Version' /tmp/b1.$$ && grep -qF '$PHP_VERSION' /tmp/b1.$$"
check "OFF: php --version is PHP $PHP_MINOR" sh -c "docker exec $C php --version | head -1 | grep -q 'PHP $PHP_MINOR'"
printf '%s\n' "$PAYLOAD" | docker exec -i "$C" sh -c 'cat > /var/www/html/evil.php'
check "OFF: control: injected vanilla PHP executes (the injection test can fail)" sh -c "curl -s http://127.0.0.1:$P/evil.php | grep -q '$MARKER'"
rm -f "$WAPP/evil.php"
if err="$(check_pear "$C")"; then pass "OFF: control: PEAR works (pear version, pear list)"; else fail "OFF: PEAR broken: $err"; fi
docker rm -f "$C" >/dev/null

# ---------------------------------------------------------------------------
echo; echo "== [2] scrambling ON (default), read-only mount =="
start t2 $((P+1)) -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+1)) "" t2
C="${CNAME_PREFIX}t2"
test_on() { # label
    local code body
    code="$(curl -s -o /tmp/b2.$$ -w '%{http_code}' -D /tmp/h2.$$ "http://127.0.0.1:$((P+1))/")"
    if [ "$code" = 200 ] && grep -qF "$PHP_VERSION" /tmp/b2.$$ && ! grep -qiE 'Parse error|Fatal error|Warning:' /tmp/b2.$$; then
        pass "$1: demo app runs under scrambled mod_php (HTTP 200, PHP-generated content, no errors)"
    else fail "$1: demo app HTTP $code: $(grep -iE 'error|warning' /tmp/b2.$$ | head -3)"; fi
    check "$1: served by Apache" grep -qi '^Server: Apache' /tmp/h2.$$
    body="$(curl -s -d name=EEtester "http://127.0.0.1:$((P+1))/")"
    check "$1: POST form handled" grep -q 'Hello, EEtester!' <<<"$body"
    check "$1: Apache loaded the scrambled libphp.so" docker exec "$C" sh -c 'cmp -s /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.scrambled && apachectl -M 2>/dev/null | grep -q php_module'
    check "$1: served copy is transformed (differs from the mounted source)" sh -c "! docker exec $C cmp -s /var/www/html/index.php /var/www/scrambled/index.php"
    local r; r="$(docker exec "$C" php -r 'echo "test";' 2>&1)"
    check "$1: vanilla php -r rejected by the scrambled CLI" grep -q 'Parse error' <<<"$r"
    printf '%s\n' "$PAYLOAD" | docker exec -i "$C" sh -c 'cat > /var/www/scrambled/evil.php'
    r="$(curl -s "http://127.0.0.1:$((P+1))/evil.php")"
    if grep -q "$MARKER" <<<"$r"; then fail "$1: INJECTION EXECUTED under scrambled PHP"
    elif grep -q 'Parse error' <<<"$r"; then pass "$1: injected vanilla PHP rejected (Parse error)"
    else fail "$1: injected file not rejected by the parser: $(head -c 200 <<<"$r")"; fi
    check "$1: legit app still works next to the rejected injection" sh -c "curl -s http://127.0.0.1:$((P+1))/ | grep -qF '$PHP_VERSION'"
    check "$1: PEAR library transformed (pearcmd.php differs from pristine)" sh -c "! docker exec $C cmp -s /usr/local/lib/php/pearcmd.php /usr/local/lib/php.ee-pristine/pearcmd.php"
    if err="$(check_pear "$C")"; then pass "$1: PEAR works under scrambled PHP (pear version, pear list)"; else fail "$1: PEAR broken: $err"; fi
    r="$(docker exec "$C" pecl version 2>&1)"
    check "$1: pecl works under scrambled PHP" sh -c "grep -q 'PEAR Version:' <<'X'
$r
X"
}
test_on "ON"
docker restart "$C" >/dev/null; wait_http $((P+1)) "" t2
test_on "ON after docker restart"
after="$(cd "$APP" && find . -type f -exec cksum {} + | sort)"
check "mounted source unmodified" [ "$before" = "$after" ]
docker rm -f "$C" >/dev/null

# ---------------------------------------------------------------------------
echo; echo "== [3] derived image: docker-php-ext-install + APACHE_DOCUMENT_ROOT =="
DCTX="$(mktemp -d)"
cat > "$DCTX/Dockerfile" <<DOCKERFILE
FROM $IMG
# upstream's documented docroot recipe
ENV APACHE_DOCUMENT_ROOT=/var/www/html/public
RUN sed -ri -e 's!/var/www/html!\${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/sites-available/*.conf
RUN docker-php-ext-install calendar
RUN php -r 'echo "build-time php: ", PHP_VERSION, "\n";'
DOCKERFILE
DAPP="$(mktemp -d)"; mkdir -p "$DAPP/public" "$DAPP/src"
cat > "$DAPP/src/lib.php" <<'PHP'
<?php
function days(int $m, int $y): int { return cal_days_in_month(CAL_GREGORIAN, $m, $y); }
PHP
cat > "$DAPP/public/index.php" <<'PHP'
<?php
require __DIR__ . '/../src/lib.php';
echo "feb-2024=", days(2, 2024), " docroot=", $_SERVER['DOCUMENT_ROOT'], "\n";
PHP
chmod -R a+rX "$DAPP"
DIMG="${CNAME_PREFIX}derived:test"
if docker build -q -t "$DIMG" "$DCTX" >/tmp/d.$$ 2>&1; then
    pass "derived image builds (docker-php-ext-install calendar, php -r at build time)"
    start t3 $((P+2)) -v "$DAPP:/var/www/html:ro" "$DIMG"
    wait_http $((P+2)) "" t3
    r="$(curl -s "http://127.0.0.1:$((P+2))/")"
    check "derived: extension + remapped APACHE_DOCUMENT_ROOT work under scrambling ($r)" grep -q '^feb-2024=29 docroot=/var/www/scrambled/public$' <<<"$r"
    check "derived: calendar loaded in the scrambled CLI" sh -c "docker exec ${CNAME_PREFIX}t3 php -m | grep -qx calendar"
    printf '%s\n' "$PAYLOAD" | docker exec -i "${CNAME_PREFIX}t3" sh -c 'cat > /var/www/scrambled/public/evil.php'
    r="$(curl -s "http://127.0.0.1:$((P+2))/evil.php")"
    check "derived: injected vanilla PHP rejected" sh -c "! grep -q '$MARKER' <<'X'
$r
X
grep -q 'Parse error' <<'X'
$r
X"
    docker rm -f "${CNAME_PREFIX}t3" >/dev/null
    docker rmi -f "$DIMG" >/dev/null
else
    fail "derived image build failed: $(tail -5 /tmp/d.$$)"
fi
rm -rf "$DCTX" "$DAPP" /tmp/d.$$

# ---------------------------------------------------------------------------
echo; echo "== [4] fail closed: token map that does not match the interpreter =="
# (these mount files over the baked snapshots, so they pin the baked dialect;
#  a failing per-container rebuild is covered by per-container-test.sh)
BAD="$(mktemp -d)"
docker run --rm "$IMG" sh -c 'cat /var/lib/encrypted-execution/token-map.json' 2>/dev/null \
  | grep -v '^\[encrypted-execution\]' | sed 's/"echo": "[^"]*"/"echo": "notthedialect1"/' > "$BAD/token-map.json"
chmod a+r "$BAD/token-map.json"
start t4 $((P+3)) -e SCRAMBLE_DIALECT=baked -v "$BAD/token-map.json:/var/lib/encrypted-execution/token-map.json:ro" "$IMG"
for _ in $(seq 1 60); do [ "$(docker inspect -f '{{.State.Running}}' "${CNAME_PREFIX}t4")" = false ] && break; sleep 0.5; done
st="$(docker inspect -f '{{.State.Running}} {{.State.ExitCode}}' "${CNAME_PREFIX}t4")"
check "mismatched dialect: container exits non-zero before serving ($st)" sh -c "[ '$st' != 'true 0' ] && [ '${st#* }' != 0 ] && ! curl -s -o /dev/null http://127.0.0.1:$((P+3))/"
check "mismatched dialect: logs the fail-closed reason" sh -c "docker logs ${CNAME_PREFIX}t4 2>&1 | grep -q 'refusing to start (fail closed)'"
docker rm -f "${CNAME_PREFIX}t4" >/dev/null; rm -rf "$BAD"

# A vanilla CLI / a vanilla Apache module in place of the scrambled snapshot
# (e.g. a botched rebuild) must also stop the container.
VAN="$(mktemp -d)"
docker create --name "${CNAME_PREFIX}t4src" "$IMG" >/dev/null
docker cp "${CNAME_PREFIX}t4src:/usr/local/bin/php.vanilla" "$VAN/php"
docker cp "${CNAME_PREFIX}t4src:/usr/lib/apache2/modules/libphp.so.vanilla" "$VAN/libphp.so"
docker rm -f "${CNAME_PREFIX}t4src" >/dev/null
chmod -R a+rX "$VAN"
fail_closed() { # label mount-src mount-dst expected-log
    start t4b $((P+3)) -e SCRAMBLE_DIALECT=baked -v "$2:$3:ro" -v "$APP:/var/www/html:ro" "$IMG"
    for _ in $(seq 1 60); do [ "$(docker inspect -f '{{.State.Running}}' "${CNAME_PREFIX}t4b")" = false ] && break; sleep 0.5; done
    local st lg
    st="$(docker inspect -f '{{.State.Running}} {{.State.ExitCode}}' "${CNAME_PREFIX}t4b")"
    lg="$(docker logs "${CNAME_PREFIX}t4b" 2>&1)"
    if [ "${st%% *}" = false ] && [ "${st#* }" != 0 ] && grep -q "$4" <<<"$lg" && grep -q 'refusing to start (fail closed)' <<<"$lg" \
        && ! curl -s -o /dev/null "http://127.0.0.1:$((P+3))/"; then
        pass "$1: container refuses to start ($(grep -m1 FATAL <<<"$lg" | sed 's/.*FATAL: //'))"
    else
        fail "$1: state=$st; log: $(grep -m2 -E 'FATAL|scrambled interpreter active' <<<"$lg")"
    fi
    docker rm -f "${CNAME_PREFIX}t4b" >/dev/null
}
fail_closed "vanilla CLI posing as scrambled" "$VAN/php" /usr/local/bin/php.scrambled 'accepts vanilla PHP'
fail_closed "vanilla Apache module posing as scrambled" "$VAN/libphp.so" /usr/lib/apache2/modules/libphp.so.scrambled 'was not built for the dialect'
rm -rf "$VAN"

# ---------------------------------------------------------------------------
echo; echo "== [5] transition alias: CMD serve =="
start t5 $((P+4)) -v "$APP:/var/www/html:ro" "$IMG" serve
wait_http $((P+4)) "" t5
check "'serve' starts Apache with the scrambled app" sh -c "curl -s http://127.0.0.1:$((P+4))/ | grep -qF '$PHP_VERSION'"
docker rm -f "${CNAME_PREFIX}t5" >/dev/null

rm -rf "$WAPP" /tmp/b1.$$ /tmp/b2.$$ /tmp/h2.$$
finish
