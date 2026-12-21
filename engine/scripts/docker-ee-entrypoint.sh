#!/usr/bin/env bash
# Entrypoint of ghcr.io/encrypted-execution/php:<version>-apache.
#
# The image at rest is an ordinary php:<version>-apache image: /usr/local/bin/php
# and Apache's libphp.so are the vanilla upstream builds, so derived images can
# `RUN docker-php-ext-install ...`, `pecl install ...`, `composer install` as
# usual. The scrambled interpreter (built into this image with a private
# dialect) is installed by THIS entrypoint, before anything else runs.
#
#   SCRAMBLE_ON_START unset / true (default)
#     1. install the scrambled CLI + Apache module; self-check that the live
#        interpreter rejects vanilla PHP (fail closed)
#     2. rebuild /usr/local/lib/php (PEAR, pecl) as a transformed copy of its
#        pristine snapshot, so `pear` / `pecl` work under the dialect
#     3. deep-copy the app from APP_ROOT (/var/www/html, may be read-only) to
#        SCRAMBLED_ROOT (/var/www/scrambled) and transform every .php file
#        into the dialect; the mounted source is never modified
#     4. point Apache at SCRAMBLED_ROOT: every `/var/www/html` in the Apache
#        config becomes SCRAMBLED_ROOT, and an APACHE_DOCUMENT_ROOT under
#        APP_ROOT is remapped the same way (upstream's documented docroot knob)
#     Any failure aborts the container: it never serves vanilla PHP.
#
#   SCRAMBLE_ON_START=false (or 0/no/off)
#     Vanilla CLI + module, /var/www/html served directly: byte-for-byte the
#     upstream image, with NO injection protection. Logs a loud warning.
#
# Then hands off to upstream's docker-php-entrypoint (CMD apache2-foreground).
set -Eeuo pipefail

APP_ROOT="${APP_ROOT:-/var/www/html}"
SCRAMBLED_ROOT="${SCRAMBLED_ROOT:-/var/www/scrambled}"
STATE="${EE_STATE_DIR:-/var/lib/encrypted-execution}"
TOKEN_MAP="$STATE/token-map.json"
TRANSFORMER="${TRANSFORMER:-/usr/local/bin/ee-transform.php}"
BINDIR=/usr/local/bin
MODDIR="${EE_APACHE_MODDIR:-/usr/lib/apache2/modules}"
PHPLIB=/usr/local/lib/php
PHPLIB_PRISTINE=/usr/local/lib/php.ee-pristine
VANILLA_PHP="$BINDIR/php.vanilla"

# All entrypoint output goes to stderr, so `docker run IMG php script.php > out`
# leaves stdout to the program, as with the upstream image.
log() { echo "[encrypted-execution] $*" >&2; }
die() { echo "[encrypted-execution] FATAL: $*" >&2; echo "[encrypted-execution] refusing to start (fail closed)" >&2; exit 1; }
trap 'die "entrypoint failed at line $LINENO: $BASH_COMMAND"' ERR

# Fail closed: only an explicit "off" value disables scrambling; unset, empty,
# or unrecognised values all keep it ON.
is_off() { case "${1:-}" in 0|false|FALSE|False|no|NO|No|off|OFF|Off) return 0;; *) return 1;; esac; }

# Install a snapshot as the live file via temp + rename (atomic per file).
activate() { # snapshot live
    cp -p "$1" "$2.ee-tmp"
    mv -f "$2.ee-tmp" "$2"
}

# Swap in a fresh copy of the PHP library tree from its pristine snapshot,
# optionally transformed into the dialect.
refresh_phplib() { # transform?
    rm -rf "$PHPLIB.ee-new"
    cp -a "$PHPLIB_PRISTINE" "$PHPLIB.ee-new"
    if [ "$1" = 1 ]; then
        "$VANILLA_PHP" "$TRANSFORMER" --dir "$PHPLIB.ee-new" "$TOKEN_MAP" php 2>&1 | sed 's/^/[encrypted-execution]   lib: /' >&2
    fi
    rm -rf "$PHPLIB"
    mv "$PHPLIB.ee-new" "$PHPLIB"
}

for f in "$BINDIR/php.vanilla" "$BINDIR/php.scrambled" "$MODDIR/libphp.so.vanilla" "$MODDIR/libphp.so.scrambled"; do
    [ -f "$f" ] || die "missing interpreter snapshot $f"
done

# One-time (per container) pristine snapshot of the PHP library tree (PEAR,
# pecl, plus anything a derived image installed there at build time).
if [ ! -d "$PHPLIB_PRISTINE" ]; then
    cp -a "$PHPLIB" "$PHPLIB_PRISTINE"
fi

if ! is_off "${SCRAMBLE_ON_START:-true}"; then
    log "scrambling ENABLED"
    [ -s "$TOKEN_MAP" ] || die "token map $TOKEN_MAP missing"

    # 1. scrambled interpreter, then prove it is live and rejects vanilla PHP
    activate "$BINDIR/php.scrambled" "$BINDIR/php"
    activate "$MODDIR/libphp.so.scrambled" "$MODDIR/libphp.so"
    cmp -s "$BINDIR/php" "$BINDIR/php.scrambled" || die "live php is not the scrambled build"
    cmp -s "$MODDIR/libphp.so" "$MODDIR/libphp.so.scrambled" || die "live libphp.so is not the scrambled build"
    # Self-check: the same probe program must be REJECTED as vanilla source and
    # RUN once transformed with this token map. This proves the live CLI is a
    # working interpreter that speaks exactly this map's dialect.
    # (keywords: if/echo, operators: ===, symbols: ( ) { } ;)
    pdir="$(mktemp -d)"
    printf '<?php if (1 === 1) { echo "ee-dialect-ok"; }\n' > "$pdir/vanilla.php"
    "$VANILLA_PHP" "$TRANSFORMER" "$pdir/vanilla.php" "$pdir/dialect.php" "$TOKEN_MAP" >/dev/null
    # (output captured first: `cmd | grep -q` under pipefail can misreport a match)
    vout="$("$BINDIR/php" -n "$pdir/vanilla.php" 2>&1 || true)"
    if grep -q ee-dialect-ok <<<"$vout"; then
        die "live interpreter accepts vanilla PHP"
    fi
    if [ "$("$BINDIR/php" -n "$pdir/dialect.php" 2>&1 || true)" != ee-dialect-ok ]; then
        die "live interpreter does not run code transformed with $TOKEN_MAP"
    fi
    rm -rf "$pdir"
    # The Apache module cannot be run here, so check its fingerprint: the
    # scrambler compiles every lexeme of the dialect (but the close tag) into zend_API.c
    # (internal default-value translation), so a module built for THIS token
    # map contains each one as a C string; a vanilla module or one from another
    # dialect does not. Same check for the CLI binary.
    for bin in "$MODDIR/libphp.so" "$BINDIR/php"; do
        "$VANILLA_PHP" -n -r '
            $map = json_decode(file_get_contents($argv[1]), true);
            $bin = file_get_contents($argv[2]);
            $kw = array_filter($map, fn($from) => ctype_alpha($from[0]), ARRAY_FILTER_USE_KEY);
            if ($kw) {
                // keyword lexemes are [a-z][a-z0-9]{8,10}: collect every such
                // NUL-terminated string in ONE pass, then look each one up
                preg_match_all("/[a-z][a-z0-9]{8,10}(?=\\0)/", $bin, $m);
                $have = array_flip($m[0]);
                foreach ($kw as $from => $to) {
                    if (!isset($have[$to])) { fwrite(STDERR, "missing lexeme for $from\n"); exit(1); }
                }
                exit(0);
            }
            // no keywords factor: symbol lexemes (may be tail-merged by the linker)
            $n = 0;
            foreach ($map as $from => $to) {
                if ($from === "?>") continue;   // the close tag is not in that table
                $n++;
                if (strpos($bin, $to . "\0") === false) { fwrite(STDERR, "missing lexeme for $from\n"); exit(1); }
            }
            exit($n > 0 ? 0 : 1);' "$TOKEN_MAP" "$bin" \
            || die "$bin was not built for the dialect in $TOKEN_MAP"
    done
    log "scrambled interpreter active (CLI + Apache module): vanilla PHP rejected, dialect verified"

    # 2. PHP library tree (PEAR / pecl) in the dialect
    refresh_phplib 1

    # 3. deep copy + transform the application
    rm -rf "$SCRAMBLED_ROOT"
    mkdir -p "$APP_ROOT"
    cp -a "$APP_ROOT" "$SCRAMBLED_ROOT"
    "$VANILLA_PHP" "$TRANSFORMER" --dir "$SCRAMBLED_ROOT" "$TOKEN_MAP" php 2>&1 | sed 's/^/[encrypted-execution]   app: /' >&2
    log "app $APP_ROOT deep-copied to $SCRAMBLED_ROOT and transformed into the dialect"

    # 4. Apache serves the transformed copy
    if [ -d /etc/apache2 ]; then
        while IFS= read -r -d '' conf; do
            sed -i "s#${APP_ROOT}#${SCRAMBLED_ROOT}#g" "$conf"
        done < <(grep -rlZ --include='*.conf' -- "$APP_ROOT" /etc/apache2 2>/dev/null || true)
        if grep -rqs --include='*.conf' -- "$APP_ROOT" /etc/apache2; then
            die "Apache config still references $APP_ROOT"
        fi
        case "${APACHE_DOCUMENT_ROOT:-}" in
            "$APP_ROOT"|"$APP_ROOT"/*)
                export APACHE_DOCUMENT_ROOT="$SCRAMBLED_ROOT${APACHE_DOCUMENT_ROOT#"$APP_ROOT"}"
                log "APACHE_DOCUMENT_ROOT remapped to $APACHE_DOCUMENT_ROOT";;
        esac
        log "Apache document root: $SCRAMBLED_ROOT"
    fi
else
    cat >&2 <<'WARN'
[encrypted-execution] ********************************************************************
[encrypted-execution] WARNING: scrambling DISABLED (SCRAMBLE_ON_START=false).
[encrypted-execution] WARNING: serving with the VANILLA interpreter. There is NO injection
[encrypted-execution] WARNING: protection: dropped-in vanilla PHP WILL execute.
[encrypted-execution] WARNING: unset SCRAMBLE_ON_START (default: true) for production.
[encrypted-execution] ********************************************************************
WARN
    log "scrambling DISABLED; serving $APP_ROOT with vanilla PHP"
    activate "$BINDIR/php.vanilla" "$BINDIR/php"
    activate "$MODDIR/libphp.so.vanilla" "$MODDIR/libphp.so"
    refresh_phplib 0
fi
trap - ERR

# Transition alias for the retired ghcr.io/encrypted-execution/scrambled-php
# image, whose default command was `serve` (PHP's built-in server).
if [ "${1:-}" = serve ]; then
    shift
    set -- apache2-foreground "$@"
fi

exec docker-php-entrypoint "$@"
