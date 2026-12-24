#!/usr/bin/env bash
# App files owned by another uid, in world-writable sticky directories.
#
# The php image's /var/www/html is 1777 (owned by www-data, upstream), and the
# deep copy to /var/www/scrambled keeps that mode. With the kernel's
# fs.protected_regular (1 or 2: on by default on many distributions, e.g. the
# GitHub arm64 runners), an O_CREAT open of an EXISTING file in such a
# directory is refused with EACCES, even for root, when the file is owned by
# neither the opener nor the directory's owner. The transformer used to
# rewrite files with file_put_contents (O_CREAT), so app files owned by any
# other uid (docker cp, a bind mount, an unpacked archive) failed to transform
# and the container refused to start (fail closed).
#
#   * app put in with `docker cp` of a tar whose files are owned by uid 1001,
#     at the top level (1777, from the image) and in a nested 1777 directory
#     owned by www-data
#   * the container starts: every file transformed, 0 failures
#   * the transformed files are served, keep their owner and mode
#   * control (only when fs.protected_regular is on in this kernel): an O_CREAT
#     write by root to such a file in the copy IS refused, so the condition
#     really was exercised; when it is off the control is reported as skipped
#
#   IMG=<image> engine/tests/app-owner-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
P=$((PORT_BASE + 65))
C="${CNAME_PREFIX}own"
PHP_VERSION="$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMG" | sed -n 's/^PHP_VERSION=//p')"

SRC="$(mktemp -d)"; trap 'cleanup_containers; rm -rf "$SRC"' EXIT
cp -a "$ENGINE_DIR/toy/demo-app/." "$SRC/"
mkdir -p "$SRC/shared"
printf '<?php echo "top-" . "ok";\n' > "$SRC/top.php"
printf '<?php echo "nested-" . "ok";\n' > "$SRC/shared/nested.php"
echo "plain text" > "$SRC/shared/readme.txt"
chmod 0644 "$SRC"/*.php "$SRC/shared"/*; chmod 1777 "$SRC/shared"

pr="$(docker run --rm --entrypoint cat "$IMG" /proc/sys/fs/protected_regular 2>/dev/null || echo '?')"
echo "== kernel fs.protected_regular=$pr (1/2: the condition this test guards is live) =="

docker rm -f "$C" >/dev/null 2>&1 || true
# EE_SERVED_WRITABLE=true: the served copy keeps the source's owners and
# modes after the transform, so the in-place rewrite (owner/mode kept) and the
# sticky-directory control can be checked there. The transform itself runs
# before the served-tree hardening either way (served-readonly-test.sh).
docker create --name "$C" -p "127.0.0.1:$P:80" -e EE_SERVED_WRITABLE=true "$IMG" >/dev/null; _started+=("$C")
# the entries, not ".": /var/www/html itself keeps the image's 1777 www-data
# (built in a container, so the owners are set the same on any host: files
# uid 1001, shared/ owned by www-data like the WordPress image's 1777 wp-content)
docker run --rm -v "$SRC:/src:ro" --entrypoint sh "$IMG" -c \
    'cp -a /src /tmp/a && chown -R 1001:1001 /tmp/a && chown 33:33 /tmp/a/shared && chmod 1777 /tmp/a/shared &&
     cd /tmp/a && tar -cf - -- *' | docker cp - "$C:/var/www/html/"
docker start "$C" >/dev/null
wait_http $P "" own
docker exec "$C" stat -c '    %A %u:%g %n' /var/www/html /var/www/html/top.php /var/www/html/shared /var/www/html/shared/nested.php 2>/dev/null

l="$(logs own)"
grep -E 'app: Transformed|FAILED|FATAL' <<<"$l" | sed 's/^/    [log] /'
check "container started (did not fail closed)" sh -c "[ \"\$(docker inspect -f '{{.State.Running}}' $C)\" = true ]"
check "every app file transformed, 0 failures" grep -qE 'app: Transformed [1-9][0-9]* PHP file\(s\), 0 failure\(s\)' <<<"$l"
check "top-level file owned by uid 1001 in the 1777 root is transformed" \
    docker exec "$C" sh -c '! cmp -s /var/www/html/top.php /var/www/scrambled/top.php'
check "nested file owned by uid 1001 in a 1777 directory is transformed" \
    docker exec "$C" sh -c '! cmp -s /var/www/html/shared/nested.php /var/www/scrambled/shared/nested.php'
check "transformed files keep owner and mode (1001:1001 0644)" sh -c "[ \"\$(docker exec $C stat -c '%u:%g %a' /var/www/scrambled/top.php /var/www/scrambled/shared/nested.php | sort -u)\" = '1001:1001 644' ]"
check "top-level file served" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/top.php)\" = top-ok ]"
check "nested file served" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/shared/nested.php)\" = nested-ok ]"
body="$(curl -s "http://127.0.0.1:$P/")"
check "app served under the dialect" grep -qF "$PHP_VERSION" <<<"$body"

case "$pr" in
    1|2)
        if [ "$(docker inspect -f '{{.State.Running}}' "$C")" != true ]; then
            fail "control: container not running, cannot probe"
        elif docker exec "$C" sh -c 'echo x >> /var/www/scrambled/shared/readme.txt' 2>/dev/null; then
            fail "control: an O_CREAT write by root to a uid-1001 file in a 1777 dir was NOT refused (fs.protected_regular=$pr)"
        else
            pass "control: an O_CREAT write by root to a uid-1001 file in a 1777 dir is refused (fs.protected_regular=$pr): the condition was exercised"
        fi ;;
    *)  echo "SKIP  control: fs.protected_regular=$pr in this kernel, the EACCES condition is not live here" ;;
esac
finish
