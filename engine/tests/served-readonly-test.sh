#!/usr/bin/env bash
# The served, transformed copy is read-only to the web server.
#
# Source tree as an upstream-style deployment has it: owned by www-data, the
# top level 1777 (the php image's /var/www/html), plus a nested 1777
# directory with a file of another uid and an executable script.
#   hardened (default)
#     * every non-link entry of /var/www/scrambled is root:root, directories
#       0755, files 0644 (0755 kept for the executable), no group/world write
#       and no sticky bit; the source in /var/www/html keeps its ownership
#     * from PHP (a page transformed into the dialect, run by Apache as
#       www-data): create, create in a subdirectory, modify, append, delete,
#       mkdir, rename, chmod in the served tree are all refused
#     * the same with `docker exec -u www-data` (shell)
#     * the EE_APP_EXCLUDE path stays a link and stays writable (PHP + shell)
#   control: EE_SERVED_WRITABLE=true
#     * the same PHP operations succeed (the source's www-data ownership is
#       kept), a warning is logged
#
#   IMG=<image> engine/tests/served-readonly-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
SRC="$(mktemp -d)"; trap 'cleanup_containers; rm -rf "$SRC"' EXIT
cp -a "$ENGINE_DIR/toy/demo-app/." "$SRC/"
mkdir -p "$SRC/sub" "$SRC/sticky" "$SRC/data" "$SRC/bin"
printf '<?php echo "victim";\n' > "$SRC/victim.php"
printf '<?php echo "victim2";\n' > "$SRC/sub/victim2.php"
printf '<?php echo "other-uid";\n' > "$SRC/sticky/other.php"
printf '#!/bin/sh\necho tool\n' > "$SRC/bin/tool.sh"
cat > "$SRC/probe.php" <<'PHP'
<?php
function probe($name, $ok) { echo $name, ':', $ok ? 'ok' : 'denied', "\n"; }
$d = __DIR__;
probe('create', @file_put_contents("$d/planted.php", 'x') !== false);
probe('create-sub', @file_put_contents("$d/sub/planted.php", 'x') !== false);
probe('create-sticky', @file_put_contents("$d/sticky/planted.php", 'x') !== false);
$h = @fopen("$d/victim.php", 'r+');
probe('modify', $h !== false && fwrite($h, ' ') === 1);
probe('append', @file_put_contents("$d/index.php", ' ', FILE_APPEND) !== false);
probe('delete', @unlink("$d/sub/victim2.php"));
probe('mkdir', @mkdir("$d/newdir"));
probe('chmod', @chmod("$d/victim.php", 0666));
probe('rename', @rename("$d/victim.php", "$d/renamed.php"));
probe('excluded-write', @file_put_contents("$d/data/w.txt", 'x') !== false);
PHP

# put the tree into a created container (built in a container, so the owners
# are the same on any host); entries, not ".": /var/www/html keeps the
# image's 1777 www-data
put_app() { # container
    docker run --rm -v "$SRC:/src:ro" --entrypoint sh "$IMG" -c \
        'cp -a /src /tmp/a && cd /tmp/a && chown -R 33:33 . && chmod 0755 sub data bin && chmod 0644 *.php sub/* sticky/* &&
         chmod 0755 bin/tool.sh && chmod 1777 sticky && chown 1001:1001 sticky/other.php && tar -cf - -- *' \
        | docker cp - "$1:/var/www/html/"
}
run_app() { # name port [env...]
    local name="$1" port="$2"; shift 2
    docker rm -f "$CNAME_PREFIX$name" >/dev/null 2>&1 || true
    docker create --name "$CNAME_PREFIX$name" -p "127.0.0.1:$port:80" -e EE_APP_EXCLUDE=data "$@" "$IMG" >/dev/null
    _started+=("$CNAME_PREFIX$name")
    put_app "$CNAME_PREFIX$name"
    docker start "$CNAME_PREFIX$name" >/dev/null
    wait_http "$port" "" "$name"
}

echo "== hardened (default) =="
P=$((PORT_BASE + 70)); C="${CNAME_PREFIX}ro"
run_app ro $P
logs ro | grep -E 'served tree|app: Transformed' | sed 's/^/    [log] /'
check "container started" sh -c "[ \"\$(docker inspect -f '{{.State.Running}}' $C)\" = true ]"
bad="$(docker exec "$C" find -P /var/www/scrambled ! -type l \( ! -user root -o ! -group root -o -perm /0022 -o -perm /1000 \) 2>&1)"
check "every served entry root:root, no group/world write, no sticky bit" [ -z "$bad" ]
[ -n "$bad" ] && head -5 <<<"$bad" | sed 's/^/    /'
check "directories 0755, files 0644" sh -c "[ \"\$(docker exec $C stat -c '%a' /var/www/scrambled /var/www/scrambled/sticky /var/www/scrambled/sub /var/www/scrambled/victim.php /var/www/scrambled/sticky/other.php | sort -u | tr '\n' ' ')\" = '644 755 ' ]"
check "an executable file keeps its execute bit (0755)" sh -c "[ \"\$(docker exec $C stat -c '%a' /var/www/scrambled/bin/tool.sh)\" = 755 ]"
check "source in /var/www/html keeps its ownership (www-data, uid 1001)" sh -c "[ \"\$(docker exec $C stat -c '%u' /var/www/html/victim.php /var/www/html/sticky/other.php | tr '\n' ' ')\" = '33 1001 ' ]"
check "excluded path is still a link to the original" sh -c "[ \"\$(docker exec $C readlink /var/www/scrambled/data)\" = /var/www/html/data ]"
out="$(curl -s "http://127.0.0.1:$P/probe.php")"
sed 's/^/    [php] /' <<<"$out"
for op in create create-sub create-sticky modify append delete mkdir chmod rename; do
    check "PHP (www-data) cannot $op in the served tree" grep -qx "$op:denied" <<<"$out"
done
check "PHP (www-data) can write the excluded path" grep -qx "excluded-write:ok" <<<"$out"
check "served files unchanged after the PHP attempts" sh -c "[ \"\$(curl -s http://127.0.0.1:$P/victim.php)\" = victim ] && [ \"\$(curl -s http://127.0.0.1:$P/sub/victim2.php)\" = victim2 ]"
for cmd in 'touch /var/www/scrambled/x' 'touch /var/www/scrambled/sticky/x' 'echo >> /var/www/scrambled/sub/victim2.php' \
           'rm -f /var/www/scrambled/sub/victim2.php' 'mkdir /var/www/scrambled/d' 'mv /var/www/scrambled/victim.php /var/www/scrambled/v2.php'; do
    if docker exec -u www-data "$C" sh -c "$cmd" 2>/dev/null; then fail "shell (www-data) could: $cmd"
    else pass "shell (www-data) cannot: $cmd"; fi
done
check "shell (www-data) can write the excluded path" docker exec -u www-data "$C" sh -c 'echo x > /var/www/scrambled/data/shell.txt'

echo "== control: EE_SERVED_WRITABLE=true =="
P=$((PORT_BASE + 71))
run_app rw $P -e EE_SERVED_WRITABLE=true
check "warning logged" grep -q 'WARNING: EE_SERVED_WRITABLE=true' <<<"$(logs rw)"
out="$(curl -s "http://127.0.0.1:$P/probe.php")"
sed 's/^/    [php] /' <<<"$out"
for op in create create-sub modify append delete mkdir chmod rename; do
    check "control: PHP (www-data) CAN $op when the source's ownership is kept" grep -qx "$op:ok" <<<"$out"
done
finish
