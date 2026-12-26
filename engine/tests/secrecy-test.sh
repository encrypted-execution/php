#!/usr/bin/env bash
# Dialect secrecy: an unprivileged user in the container (www-data, i.e. any
# arbitrary-file-read bug in the served app) must not be able to read what
# reveals the container's dialect:
#   * the token map and the state directory
#   * the scrambled Apache module (live libphp.so and its snapshot)
#   * the scrambled CLI (live php and its snapshot): execute-only
#   * the build tree (patched scanner sources, generated scanner, objects,
#     unstripped binaries) and the pristine PEAR copy
#   * the Apache workers' /proc (environ, mem) and PID 1's environment
#   * SCRAMBLE_SEED: not in the environment PHP sees (getenv, $_SERVER,
#     /proc/self/environ, phpinfo), nor in ANY process argv while the
#     per-container dialect is being built
#   * php.vanilla: root-only 0700, so www-data can neither read nor execute it
#   * no lexeme of the dialect in the container log (fingerprint only)
# checked twice: as `docker exec -u www-data` (shell) and from PHP running in
# an Apache worker (HTTP).
# Positive controls: www-data can still RUN the scrambled CLI (dialect code
# runs, vanilla is rejected); Apache serves the app; the probe DETECTS a
# readable file (token map + sources loosened in the running container), and
# the entrypoint re-hardens them on `docker restart`.
#
#   IMG=<image> engine/tests/secrecy-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/demo-app"
P=$((PORT_BASE + 50))
MAP=/var/lib/encrypted-execution/token-map.json
SRC=/usr/local/src/encrypted-execution/php
SEED="secrecy-test-seed-$$-$RANDOM"
C="${CNAME_PREFIX}sec"

# Everything that must be unreadable for www-data. Directories are probed by
# listing them, files by reading one byte.
SECRETS=(
    "$MAP" /var/lib/encrypted-execution
    /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.scrambled
    /usr/local/bin/php /usr/local/bin/php.scrambled /usr/local/bin/php.vanilla
    "$SRC" "$SRC/Zend/zend_language_scanner.l" "$SRC/Zend/zend_language_scanner.c"
    "$SRC/Zend/zend_language_scanner_defs.h" "$SRC/Zend/zend_API.c"
    "$SRC/libs/libphp.so" "$SRC/sapi/cli/php"
    /usr/local/lib/php.ee-pristine /usr/local/lib/php.ee-pristine/pearcmd.php
    /proc/1/environ
)

# probe_shell CONTAINER -> prints every secret www-data CAN read (none: empty)
probe_shell() {
    local wpids
    wpids="$(docker exec "$1" sh -c 'for d in /proc/[0-9]*; do
        [ "$(cat $d/comm 2>/dev/null)" = apache2 ] && grep -q "^Uid:[[:space:]]*33[[:space:]]" $d/status 2>/dev/null && echo ${d#/proc/}
    done' | head -2)"
    local -a extra=()
    for w in $wpids; do extra+=("/proc/$w/environ" "/proc/$w/mem"); done
    docker exec -u www-data "$1" sh -c '
        for f in "$@"; do
            if [ -d "$f" ]; then ls "$f" >/dev/null 2>&1 && echo "$f"
            else case "$f" in
                */mem) dd if="$f" bs=1 count=1 skip=4096 >/dev/null 2>&1 && echo "$f";;
                *) head -c1 "$f" >/dev/null 2>&1 && echo "$f";;
            esac; fi
        done' sh "${SECRETS[@]}" "${extra[@]}"
    [ -n "$wpids" ] || echo "(no apache worker found to probe)"
}

# transform a vanilla PHP file (stdin) into the container's dialect, as root
xform() { docker exec -i "$1" sh -c "cat > /tmp/x.php && php.vanilla /usr/local/bin/ee-transform.php /tmp/x.php /tmp/x.d.php $MAP >/dev/null && cat /tmp/x.d.php && rm -f /tmp/x.php /tmp/x.d.php"; }

PROBE_PHP='<?php
header("Content-Type: text/plain");
$seed = strrev($_GET["rseed"] ?? "");   // reversed: the request line itself (access log, $_SERVER) must not contain it
foreach (explode(",", $_GET["f"]) as $f) {
    $r = is_dir($f) ? @scandir($f) : @file_get_contents($f, false, null, 0, 1);
    if ($r !== false && $r !== "") echo "READABLE ", $f, "\n";
}
if ($seed !== "") {
    if (getenv("SCRAMBLE_SEED") !== false) echo "LEAK getenv\n";
    if (strpos(var_export($_SERVER, true), $seed) !== false) echo "LEAK _SERVER\n";
    if (strpos((string) @file_get_contents("/proc/self/environ"), $seed) !== false) echo "LEAK /proc/self/environ\n";
    ob_start(); phpinfo(); $info = ob_get_clean();
    if (strpos($info, $seed) !== false) echo "LEAK phpinfo\n";
}
echo "probe-done uid=", posix_getuid(), "\n";
'

echo "== container with a per-container dialect from SCRAMBLE_SEED =="
start sec $P -e SCRAMBLE_SEED="$SEED" -v "$APP:/var/www/html:ro" "$IMG"

# Inspect real /proc command lines throughout the first-start build. The test
# seed reaches this scan through the scanner process's ENVIRONMENT, never its
# own argv; only process IDs are reported, never command lines or the seed.
startup_build_seen=0
startup_argv_leak=0
for _ in $(seq 1 240); do
    scan="$(docker exec -e EE_TEST_SEED="$SEED" "$C" sh -c '
        build=0
        for d in /proc/[0-9]*; do
            [ -r "$d/cmdline" ] || continue
            comm="$(cat "$d/comm" 2>/dev/null)"
            cmdline="$(tr "\\000" " " < "$d/cmdline" 2>/dev/null)"
            # A shebang script has its interpreter (bash) in comm, not its path.
            case "$comm" in
                bash) case "$cmdline" in "bash "*"ee-build-dialect "*) build=1;; esac;;
                php-scrambler) build=1;;
            esac
            case "$cmdline" in *"$EE_TEST_SEED"*) echo "ARGV_LEAK ${d#/proc/}";; esac
        done
        [ "$build" -eq 0 ] || echo BUILD_SEEN
    ' 2>/dev/null)"
    grep -q '^BUILD_SEEN$' <<<"$scan" && startup_build_seen=1
    grep -q '^ARGV_LEAK ' <<<"$scan" && startup_argv_leak=1
    [ "$startup_build_seen" -eq 0 ] || break
    [ "$(docker inspect -f '{{.State.Running}}' "$C" 2>/dev/null)" = true ] || break
    sleep 0.05
done
wait_http $P "" sec
check "startup regression observed the real per-container dialect build in /proc" [ "$startup_build_seen" -eq 1 ]
check "SCRAMBLE_SEED absent from every process argv during dialect build" [ "$startup_argv_leak" -eq 0 ]
check "app served" sh -c "curl -s http://127.0.0.1:$P/ | grep -q 'PHP Version'"

echo; echo "== www-data shell (docker exec -u www-data) =="
r="$(probe_shell "$C")"
if [ -z "$r" ]; then pass "www-data cannot read any of ${#SECRETS[@]} dialect paths nor the Apache workers' /proc environ+mem"
else fail "www-data can read: $(tr '\n' ' ' <<<"$r")"; fi
ls_out="$(docker exec "$C" stat -c '%a %U %n' "$MAP" /var/lib/encrypted-execution "$SRC" \
    /usr/local/bin/php /usr/local/bin/php.scrambled /usr/local/bin/php.vanilla /usr/lib/apache2/modules/libphp.so /usr/lib/apache2/modules/libphp.so.scrambled \
    /usr/local/lib/php.ee-pristine 2>&1)"
sed 's/^/      /' <<<"$ls_out"
check "php.vanilla is root:root 0700" [ "$(docker exec "$C" stat -c '%u:%g:%a' /usr/local/bin/php.vanilla)" = 0:0:700 ]
# exec from an unprivileged shell, so the kernel performs the executable's
# permission check as www-data inside the container (Docker Desktop's direct
# `docker exec -u` path opens the first binary before that check).
if docker exec -u www-data "$C" sh -c 'exec /usr/local/bin/php.vanilla -n -r '\''echo "must-not-run";'\''' >/dev/null 2>&1; then
    fail "www-data can execute php.vanilla"
else pass "www-data cannot execute root-only php.vanilla"; fi
r="$(docker exec "$C" php.vanilla -n -r 'echo "root-vanilla-ok";' 2>&1)"
check "root can still execute php.vanilla (transformation positive control)" [ "$r" = root-vanilla-ok ]

echo; echo "== PHP in an Apache worker (HTTP) =="
xform "$C" <<<"$PROBE_PHP" | docker exec -i "$C" sh -c 'cat > /var/www/scrambled/probe.php'
files="$(IFS=,; echo "${SECRETS[*]}")"
r="$(curl -s -G "http://127.0.0.1:$P/probe.php" --data-urlencode "f=$files" --data-urlencode "rseed=$(rev <<<"$SEED")")"
check "probe ran in an Apache worker as www-data" grep -q '^probe-done uid=33$' <<<"$r"
check "PHP in the worker cannot read any dialect path" sh -c "! grep -q '^READABLE' <<'X'
$r
X"
check "SCRAMBLE_SEED not visible to PHP (getenv, \$_SERVER, /proc/self/environ, phpinfo)" sh -c "! grep -q '^LEAK' <<'X'
$r
X"
grep -E '^(READABLE|LEAK)' <<<"$r" | sed 's/^/      /'

echo; echo "== logs: fingerprint only =="
lexemes="$(docker exec "$C" php.vanilla -r '
    foreach (json_decode(file_get_contents($argv[1]), true) as $from => $to)
        if (ctype_alnum($to) && strlen($to) >= 6) echo $to, "\n";' "$MAP")"
n="$(wc -l <<<"$lexemes" | tr -d ' ')"
lg="$(logs sec)"
leaked="$(grep -oFf <(printf '%s\n' "$lexemes") <<<"$lg" | sort -u | head -3)"
check "container log contains none of the $n keyword lexemes" [ "$n" -gt 10 -a -z "$leaked" ]
check "container log contains no SCRAMBLE_SEED" sh -c "! grep -qF '$SEED' <<'X'
$lg
X"
check "container log has the dialect fingerprint" grep -q 'dialect fingerprint: [0-9a-f]\{16\}' <<<"$lg"

echo; echo "== www-data can still use the scrambled CLI (execute-only) =="
xform "$C" <<<'<?php if (1 === 1) { echo "cli-" . "ok"; }' | docker exec -i "$C" sh -c 'cat > /tmp/cli.php && chmod 644 /tmp/cli.php'
r="$(docker exec -u www-data "$C" php /tmp/cli.php 2>&1)"
check "www-data runs dialect code with the scrambled php ($r)" [ "$r" = cli-ok ]
r="$(docker exec -u www-data "$C" php -r 'echo "van" . "illa";' 2>&1)"
check "www-data: vanilla php -r rejected" sh -c "grep -q 'Parse error' <<'X'
$r
X"

echo; echo "== control: the probe detects readable dialect material =="
docker exec "$C" sh -c "chmod 0755 /var/lib/encrypted-execution $SRC && chmod 0644 $MAP /usr/lib/apache2/modules/libphp.so"
r="$(probe_shell "$C")"
if grep -qx "$MAP" <<<"$r" && grep -qx "$SRC/Zend/zend_language_scanner.l" <<<"$r" && grep -qx /usr/lib/apache2/modules/libphp.so <<<"$r"; then
    pass "control: loosened token map, sources and libphp.so are reported readable"
else fail "control: probe missed loosened files (got: $(tr '\n' ' ' <<<"$r"))"; fi
r="$(curl -s -G "http://127.0.0.1:$P/probe.php" --data-urlencode "f=$files")"
check "control: the HTTP probe reports the loosened token map" grep -qx "READABLE $MAP" <<<"$r"

echo; echo "== docker restart re-hardens =="
docker restart "$C" >/dev/null; wait_http $P "" sec
r="$(probe_shell "$C")"
if [ -z "$r" ]; then pass "after restart: www-data cannot read any dialect path again"
else fail "after restart, www-data can read: $(tr '\n' ' ' <<<"$r")"; fi
check "after restart: app served" sh -c "curl -s http://127.0.0.1:$P/ | grep -q 'PHP Version'"
docker rm -f "$C" >/dev/null
finish
