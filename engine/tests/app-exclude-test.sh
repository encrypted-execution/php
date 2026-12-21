#!/usr/bin/env bash
# EE_APP_EXCLUDE: paths of the app that are NOT deep-copied and transformed
# but symlinked to the original (data directories such as wp-content/uploads).
#   * excluded directories / files become symlinks into /var/www/html; their
#     content is untouched (never transformed), the mount is never modified
#   * ':' and newline separators, ./ prefixes and trailing slashes accepted;
#     a missing directory is created in a writable mount
#   * static files are served through the link; writes through it land in
#     the original (persist across restarts)
#   * a vanilla PHP file in an excluded path does NOT execute (Parse error);
#     control: without the exclusion the same file is copied + transformed
#     at start, so it WOULD execute
#   * the rest of the app is transformed and served as usual
#   * an unsafe entry (absolute, ..) stops the container (fail closed)
#
#   IMG=<image> engine/tests/app-exclude-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/demo-app"
P=$((PORT_BASE + 60))
PHP_VERSION="$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMG" | sed -n 's/^PHP_VERSION=//p')"

WAPP="$(mktemp -d)"; cp -a "$APP/." "$WAPP/"
mkdir -p "$WAPP/data/uploads/2026" "$WAPP/lib"
echo "static-upload-content" > "$WAPP/data/uploads/2026/static.txt"
printf '%s\n' "$PAYLOAD" > "$WAPP/data/uploads/2026/evil.php"
printf '%s\n' "$PAYLOAD" > "$WAPP/single.php"
printf '<?php echo "lib-" . "ok";\n' > "$WAPP/lib/ok.php"
chmod -R a+rwX "$WAPP"
sums() { (cd "$WAPP" && find . -path ./cache -prune -o -type f ! -name 'written-*' -exec cksum {} + | sort); }
before="$(sums)"
C="${CNAME_PREFIX}ex"
EXCL="data/uploads/:./single.php
cache"

echo "== EE_APP_EXCLUDE='$(tr '\n' '|' <<<"$EXCL")' (writable mount) =="
start ex $P -e EE_APP_EXCLUDE="$EXCL" -v "$WAPP:/var/www/html" "$IMG"
wait_http $P "" ex
logs ex | grep 'EE_APP_EXCLUDE' | sed 's/^/    [log] /'
check "excluded dir is a symlink to the original" sh -c "[ \"\$(docker exec $C readlink /var/www/scrambled/data/uploads)\" = /var/www/html/data/uploads ]"
check "excluded file is a symlink to the original" sh -c "[ \"\$(docker exec $C readlink /var/www/scrambled/single.php)\" = /var/www/html/single.php ]"
check "missing excluded dir created in the mount and linked" sh -c "[ -d '$WAPP/cache' ] && [ \"\$(docker exec $C readlink /var/www/scrambled/cache)\" = /var/www/html/cache ]"
check "non-excluded sibling of an excluded path is a transformed copy" sh -c "[ ! -L '$WAPP/data' ] && docker exec $C sh -c '[ -d /var/www/scrambled/data ] && [ ! -L /var/www/scrambled/data ] && ! cmp -s /var/www/html/lib/ok.php /var/www/scrambled/lib/ok.php'"
check "mounted source unmodified (excluded files never transformed)" [ "$before" = "$(sums)" ]

body="$(curl -s "http://127.0.0.1:$P/")"
check "app still served under the dialect" sh -c "grep -qF '$PHP_VERSION' <<'X'
$body
X"
check "transformed lib file runs" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/lib/ok.php)\" = lib-ok ]"
check "static file served through the excluded link" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/data/uploads/2026/static.txt)\" = static-upload-content ]"
for u in data/uploads/2026/evil.php single.php; do
    r="$(curl -s "http://127.0.0.1:$P/$u")"
    if grep -q "$MARKER" <<<"$r"; then fail "vanilla PHP in excluded $u EXECUTED"
    elif grep -q 'Parse error' <<<"$r"; then pass "vanilla PHP in excluded $u not executed (Parse error)"
    else fail "excluded $u: unexpected response: $(head -c 200 <<<"$r")"; fi
done
docker exec -u www-data "$C" sh -c 'echo persisted > /var/www/scrambled/data/uploads/written-by-app.txt'
check "app writes through the link land in the original" grep -qx persisted "$WAPP/data/uploads/written-by-app.txt"

docker restart "$C" >/dev/null; wait_http $P "" ex
check "after restart: written file still served" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/data/uploads/written-by-app.txt)\" = persisted ]"
r="$(curl -s "http://127.0.0.1:$P/data/uploads/2026/evil.php")"
check "after restart: excluded vanilla PHP still not executed" sh -c "! grep -q '$MARKER' <<'X'
$r
X
grep -q 'Parse error' <<'X'
$r
X"
check "after restart: mounted source unmodified" [ "$before" = "$(sums)" ]
docker rm -f "$C" >/dev/null

echo; echo "== control: same app WITHOUT EE_APP_EXCLUDE =="
start exc $((P+1)) -v "$WAPP:/var/www/html:ro" "$IMG"
wait_http $((P+1)) "" exc
r="$(curl -s "http://127.0.0.1:$((P+1))/data/uploads/2026/evil.php")"
check "control: without the exclusion the uploaded vanilla file is copied + transformed at start, and executes" grep -q "$MARKER" <<<"$r"
docker rm -f "${CNAME_PREFIX}exc" >/dev/null

echo; echo "== read-only mount, excluded path missing =="
start exr $((P+2)) -e EE_APP_EXCLUDE=does/not/exist -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+2)) "" exr
check "starts and serves; warns about the missing path" sh -c "curl -s http://127.0.0.1:$((P+2))/ | grep -qF '$PHP_VERSION' && docker logs ${CNAME_PREFIX}exr 2>&1 | grep -q 'does not exist'"
docker rm -f "${CNAME_PREFIX}exr" >/dev/null

n=0; echo; echo "== fail closed: unsafe entries =="
for bad in /etc ../etc 'data/../..' '.'; do
    name="exb$((++n))"
    start "$name" $((P+3)) -e EE_APP_EXCLUDE="$bad" -v "$APP:/var/www/html:ro" "$IMG"
    for _ in $(seq 1 120); do [ "$(docker inspect -f '{{.State.Running}}' "$CNAME_PREFIX$name")" = false ] && break; sleep 0.5; done
    st="$(docker inspect -f '{{.State.Running}} {{.State.ExitCode}}' "$CNAME_PREFIX$name")"
    lg="$(logs "$name")"   # captured first: `cmd | grep -q` under pipefail can misreport a match
    if [ "$st" = "false 1" ] && grep -q 'must be a plain relative path' <<<"$lg"; then
        pass "EE_APP_EXCLUDE='$bad' refused, container stopped"
    else fail "EE_APP_EXCLUDE='$bad': state=$st $(grep -m2 -E 'FATAL|EXCLUDE' <<<"$lg")"; fi
    docker rm -f "$CNAME_PREFIX$name" >/dev/null
done
rm -rf "$WAPP"
finish
