#!/usr/bin/env bash
# Entrypoint of ghcr.io/encrypted-execution/php:<version>-apache.
#
# The image at rest is an ordinary php:<version>-apache image: /usr/local/bin/php
# and Apache's libphp.so are the vanilla upstream builds, so derived images can
# `RUN docker-php-ext-install ...`, `pecl install ...`, `composer install` as
# usual. The scrambled interpreter is installed by THIS entrypoint, before
# anything else runs.
#
#   SCRAMBLE_ON_START unset / true (default)
#     0. SCRAMBLE_DIALECT=per-container (default): on the container's FIRST
#        start, generate a fresh dialect (random, or SCRAMBLE_SEED if set) and
#        rebuild the scrambled CLI + Apache module from the build tree kept in
#        the image (ee-build-dialect, ~5-15 s). Restarts of the same container
#        reuse it; a new container gets a new one. If the rebuild fails the
#        container stops (it never falls back to the baked or vanilla build).
#        SCRAMBLE_DIALECT=baked: use the dialect built into the image (fast
#        start; every container of this image shares it).
#     1. install the scrambled CLI + Apache module; self-check that the live
#        interpreter rejects vanilla PHP (fail closed)
#     2. rebuild /usr/local/lib/php (PEAR, pecl) as a transformed copy of its
#        pristine snapshot, so `pear` / `pecl` work under the dialect
#     3. deep-copy the app from APP_ROOT (/var/www/html, may be read-only) to
#        SCRAMBLED_ROOT (/var/www/scrambled) and transform every .php file
#        into the dialect; the mounted source is never modified. Paths listed
#        in EE_APP_EXCLUDE (relative to APP_ROOT, ':' or newline separated,
#        e.g. wp-content/uploads) are not copied or transformed: the copy gets
#        a symlink to the original instead (data directories). PHP files
#        reached through them are vanilla, so they do not parse.
#        The served copy is then root:root, directories 0755, files 0644
#        (0755 with an execute bit), so the web server cannot change served
#        code; excluded paths keep their own ownership and modes.
#        EE_SERVED_WRITABLE=true keeps the source's ownership and modes
#        (warning logged).
#     4. point Apache at SCRAMBLED_ROOT: every `/var/www/html` in the Apache
#        config becomes SCRAMBLED_ROOT, and an APACHE_DOCUMENT_ROOT under
#        APP_ROOT is remapped the same way (upstream's documented docroot knob)
#     5. dialect secrecy: the token map, the build tree, the scrambled
#        libphp.so and the pristine PEAR copy are root-only; php.vanilla is
#        root-only (0700), the scrambled CLI is execute-only (0711), and
#        SCRAMBLE_SEED is removed from the environment Apache and PHP inherit.
#        www-data cannot read the dialect material or run the vanilla CLI.
#     Any failure aborts the container: it never serves vanilla PHP.
#
#   SCRAMBLE_ON_START=false (or 0/no/off)
#     Vanilla CLI + module, /var/www/html served directly: byte-for-byte the
#     upstream image, with NO injection protection. Logs a loud warning.
#
#   SCRAMBLE_OPEN_TAG=true|inert (opt-in, default false): the dialect also has
#     secret open tags; a vanilla `<?php` / `<?=` is trapped (true: ParseError
#     "encrypted-execution: vanilla PHP open tag ...") or inert (served as
#     inline HTML, logged). Read by ee-build-dialect; baked dialects take it
#     from --build-arg SCRAMBLE_OPEN_TAG.
#
#   SCRAMBLE_GRAMMAR=true (opt-in, default false): the dialect also has its own
#     statement structure (grammar scrambling: e.g. `if` written body-first,
#     see engine/docs/grammar-scrambling.md); code in the dialect's lexemes but
#     vanilla statement order does not parse. Read by ee-build-dialect; baked
#     dialects take it from --build-arg SCRAMBLE_GRAMMAR.
#     With a scrambled grammar, display_errors is turned OFF
#     (conf.d/zz-encrypted-execution-grammar.ini): a syntax error's line
#     number would let a visitor probe the grammar (see the grammar doc,
#     "Error messages"). Errors still go to the log (log_errors=On).
#
#   EE_DISPLAY_ERRORS=on (debugging only): keep PHP's display_errors setting
#     with a scrambled grammar (logs a warning). Without a scrambled grammar
#     the setting is never touched.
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
EE_PHP_SRC="${EE_PHP_SRC:-/usr/local/src/encrypted-execution/php}"

# All entrypoint output goes to stderr, so `docker run IMG php script.php > out`
# leaves stdout to the program, as with the upstream image.
log() { echo "[encrypted-execution] $*" >&2; }
die() { echo "[encrypted-execution] FATAL: $*" >&2; echo "[encrypted-execution] refusing to start (fail closed)" >&2; exit 1; }
trap 'die "entrypoint failed at line $LINENO: $BASH_COMMAND"' ERR

# Fail closed: only an explicit "off" value disables scrambling; unset, empty,
# or unrecognised values all keep it ON.
is_off() { case "${1:-}" in 0|false|FALSE|False|no|NO|No|off|OFF|Off) return 0;; *) return 1;; esac; }
# Opt-ins that loosen a protection need an explicit "on" value.
is_on() { case "${1:-}" in 1|true|TRUE|True|yes|YES|Yes|on|ON|On) return 0;; *) return 1;; esac; }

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
    chmod 0755 "$PHPLIB.ee-new"   # the pristine snapshot itself is root-only
    if [ "$1" = 1 ]; then
        "$VANILLA_PHP" "$TRANSFORMER" --dir "$PHPLIB.ee-new" "$TOKEN_MAP" php 2>&1 | sed 's/^/[encrypted-execution]   lib: /' >&2
    fi
    rm -rf "$PHPLIB"
    mv "$PHPLIB.ee-new" "$PHPLIB"
}

# Dialect secrecy: make everything that reveals the dialect root-only (also
# repairs a derived image that loosened permissions), then verify it.
# harden_dialect [live]: with "live", also the installed (scrambled) php and
# libphp.so. Runs as root before any unprivileged process exists.
harden_dialect() {
    local f php=() mod=()
    php=("$BINDIR/php.scrambled"); mod=("$MODDIR/libphp.so.scrambled")
    if [ "${1:-}" = live ]; then php+=("$BINDIR/php"); mod+=("$MODDIR/libphp.so"); fi
    chown root:root "$STATE" "$EE_PHP_SRC" "$PHPLIB_PRISTINE" "$VANILLA_PHP" "${php[@]}" "${mod[@]}"
    chmod 0700 "$STATE" "$EE_PHP_SRC" "$PHPLIB_PRISTINE" "$VANILLA_PHP"
    chmod 0711 "${php[@]}"     # execute-only: www-data may run the CLI, not read it
    chmod 0600 "${mod[@]}"     # Apache loads modules as root, before forking workers
    [ ! -e "$TOKEN_MAP" ] || { chown root:root "$TOKEN_MAP"; chmod 0600 "$TOKEN_MAP"; }
    for f in "$STATE" "$EE_PHP_SRC" "$PHPLIB_PRISTINE" "$TOKEN_MAP" "$VANILLA_PHP" "${php[@]}" "${mod[@]}"; do
        [ -e "$f" ] || continue
        case "$(stat -c '%u %a' "$f")" in
            "0 700"|"0 600"|"0 711") ;;
            *) die "dialect material $f is not root-only ($(stat -c '%U %a' "$f"))";;
        esac
    done
}

# EE_APP_EXCLUDE: relative paths under APP_ROOT that are symlinked into the
# served copy instead of copied + transformed. Fills EXCLUDES (normalised);
# dies on an unsafe entry.
app_excludes() {
    local p raw="${EE_APP_EXCLUDE:-}"
    EXCLUDES=()
    while IFS= read -r p; do
        p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"   # trim
        while [ "${p#./}" != "$p" ]; do p="${p#./}"; done
        while [ "${p%/}" != "$p" ]; do p="${p%/}"; done
        [ -n "$p" ] || continue
        case "/$p/" in
            //*|*/../*|*/./*|*//*) die "EE_APP_EXCLUDE entry '$p' must be a plain relative path under $APP_ROOT";;
        esac
        EXCLUDES+=("$p")
    done <<<"${raw//:/$'\n'}"
}

# Deep-copy APP_ROOT to SCRAMBLED_ROOT, leaving out the excluded paths.
copy_app() {
    local -a ex=() kept=() targs=()
    local p q skip
    app_excludes
    ex=("${EXCLUDES[@]}")
    rm -rf "$SCRAMBLED_ROOT"
    mkdir -p "$APP_ROOT"
    if [ "${#ex[@]}" -eq 0 ]; then
        cp -a "$APP_ROOT" "$SCRAMBLED_ROOT"
        return
    fi
    # an entry inside another excluded entry is already covered by its parent
    for p in "${ex[@]}"; do
        skip=0
        for q in "${ex[@]}"; do case "$p" in "$q"/*) skip=1;; esac; done
        [ "$skip" = 1 ] || kept+=("$p")
    done
    for p in "${kept[@]}"; do targs+=("--exclude=./$p"); done
    mkdir -p "$SCRAMBLED_ROOT"
    tar -C "$APP_ROOT" --anchored --no-wildcards "${targs[@]}" -cf - . | tar -C "$SCRAMBLED_ROOT" -xf -
    for p in "${kept[@]}"; do
        if [ ! -e "$APP_ROOT/$p" ] && [ ! -L "$APP_ROOT/$p" ]; then
            if mkdir -p "$APP_ROOT/$p" 2>/dev/null; then
                log "EE_APP_EXCLUDE: created missing $APP_ROOT/$p"
            else
                log "EE_APP_EXCLUDE: WARNING: $APP_ROOT/$p does not exist (and cannot be created); linking anyway"
            fi
        fi
        mkdir -p "$(dirname "$SCRAMBLED_ROOT/$p")"
        # the parent must be a real directory of the copy, never a link out of it
        case "$(cd "$(dirname "$SCRAMBLED_ROOT/$p")" && pwd -P)/" in
            "$(cd "$SCRAMBLED_ROOT" && pwd -P)"/*) ;;
            *) die "EE_APP_EXCLUDE entry '$p' resolves outside $SCRAMBLED_ROOT";;
        esac
        rm -rf "${SCRAMBLED_ROOT:?}/$p"
        ln -s "$APP_ROOT/$p" "$SCRAMBLED_ROOT/$p"
        log "EE_APP_EXCLUDE: $SCRAMBLED_ROOT/$p -> $APP_ROOT/$p (not copied, not transformed)"
    done
}

# The served, transformed tree is code: the web server must not be able to
# change it. Everything copied into SCRAMBLED_ROOT becomes root:root,
# directories 0755, files 0644 (0755 if the source file had an execute bit):
# no world-writable or sticky bits, nothing www-data can create, modify or
# delete. EE_APP_EXCLUDE links are not followed: an excluded path keeps the
# original's ownership and modes (the supported way to give the app a
# writable directory: uploads, caches). EE_SERVED_WRITABLE=true keeps the
# source's ownership and modes instead (logs a warning).
harden_served() {
    if is_on "${EE_SERVED_WRITABLE:-}"; then
        log "WARNING: EE_SERVED_WRITABLE=$EE_SERVED_WRITABLE: $SCRAMBLED_ROOT keeps the source's ownership and modes; if the web server can write it, it can change served code (use EE_APP_EXCLUDE for writable directories instead)"
        return
    fi
    if [ -n "${EE_SERVED_WRITABLE:-}" ] && ! is_off "$EE_SERVED_WRITABLE"; then
        log "EE_SERVED_WRITABLE='$EE_SERVED_WRITABLE' not recognised: served tree hardened (set true to opt out)"
    fi
    # find never follows symlinks (-P): the EE_APP_EXCLUDE links' targets are
    # left alone, and the links themselves carry no permissions
    find -P "$SCRAMBLED_ROOT" ! -type l -exec chown root:root {} +
    find -P "$SCRAMBLED_ROOT" -type d -exec chmod 0755 {} +
    find -P "$SCRAMBLED_ROOT" -type f -perm /0111 -exec chmod 0755 {} +
    find -P "$SCRAMBLED_ROOT" -type f ! -perm /0111 -exec chmod 0644 {} +
    # anything else (fifos, sockets, devices: not code) loses group/other write
    find -P "$SCRAMBLED_ROOT" ! -type l ! -type d ! -type f -exec chmod go-w,-t {} +
    log "served tree $SCRAMBLED_ROOT: root:root, directories 0755, files 0644/0755 (not writable by the web server; EE_APP_EXCLUDE paths keep their own)"
}

for f in "$BINDIR/php.vanilla" "$BINDIR/php.scrambled" "$MODDIR/libphp.so.vanilla" "$MODDIR/libphp.so.scrambled"; do
    [ -f "$f" ] || die "missing interpreter snapshot $f"
done

# One-time (per container) pristine snapshot of the PHP library tree (PEAR,
# pecl, plus anything a derived image installed there at build time).
if [ ! -d "$PHPLIB_PRISTINE" ]; then
    cp -a "$PHPLIB" "$PHPLIB_PRISTINE"
fi

# display_errors with a scrambled grammar (set below; never touched otherwise)
GRAMMAR_INI="${PHP_INI_DIR:-/usr/local/etc/php}/conf.d/zz-encrypted-execution-grammar.ini"
rm -f "$GRAMMAR_INI"

if ! is_off "${SCRAMBLE_ON_START:-true}"; then
    log "scrambling ENABLED"
    # 0. which dialect: a fresh one per container (default) or the baked one
    case "${SCRAMBLE_DIALECT:-per-container}" in
        per-container)
            marker="$STATE/per-container-dialect"
            if [ -f "$marker" ]; then
                log "per-container dialect: reusing this container's dialect (generated $(cat "$marker"))"
            else
                log "per-container dialect: generating a fresh dialect and rebuilding the interpreter ..."
                t0=$EPOCHREALTIME
                rm -f "$STATE/per-container-dialect.pending"
                SCRAMBLE_SEED="${SCRAMBLE_SEED:-}" ee-build-dialect --factors "${SCRAMBLE_FACTORS:-all}" --scanner-opt "${EE_SCANNER_OPT:-O1}" \
                    2>&1 | sed 's/^/[encrypted-execution]   build: /' >&2 \
                    || die "per-container dialect build failed"
                secs="$(awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.1f", b - a }')"
                # the marker is written only after the self-check below passes
                echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) in ${secs}s" > "$STATE/per-container-dialect.pending"
                log "per-container dialect built in ${secs}s"
            fi;;
        baked)
            log "baked dialect (SCRAMBLE_DIALECT=baked): shared by every container of this image";;
        *)
            die "SCRAMBLE_DIALECT must be per-container or baked, not '${SCRAMBLE_DIALECT}'";;
    esac
    [ -s "$TOKEN_MAP" ] || die "token map $TOKEN_MAP missing"
    log "dialect fingerprint: $(sha256sum "$TOKEN_MAP" | cut -c1-16)"
    # opt-in secret open tags (SCRAMBLE_OPEN_TAG): asked for, the dialect must
    # have them (a baked dialect or a reused per-container one may not)
    if grep -q '^  "<?php":' "$TOKEN_MAP"; then
        log "open tags: secret (this dialect's own <?php / <?=)"
    elif ! is_off "${SCRAMBLE_OPEN_TAG:-false}"; then
        die "SCRAMBLE_OPEN_TAG=${SCRAMBLE_OPEN_TAG} but this dialect has no secret open tag (baked without --build-arg SCRAMBLE_OPEN_TAG, or a container first started without it)"
    fi

    if grep -q '^  "@grammar\.' "$TOKEN_MAP"; then
        log "grammar: scrambled ($(grep -c '^  "@grammar\.' "$TOKEN_MAP") constructs in this dialect's own order)"
        # a visible syntax error is a grammar oracle (its line tells whether a
        # candidate statement order parsed): errors go to the log only
        if is_on "${EE_DISPLAY_ERRORS:-}"; then
            log "WARNING: EE_DISPLAY_ERRORS=$EE_DISPLAY_ERRORS with a scrambled grammar: syntax errors shown to clients reveal the grammar (debugging only)"
        else
            if [ -n "${EE_DISPLAY_ERRORS:-}" ] && ! is_off "$EE_DISPLAY_ERRORS"; then
                log "WARNING: EE_DISPLAY_ERRORS='$EE_DISPLAY_ERRORS' not recognised: display_errors Off (use on to enable visible errors)"
            fi
            printf '%s\n' '; encrypted-execution (docker-ee-entrypoint): this dialect has a scrambled grammar.' \
                '; A syntax error shown to a client tells, by its line, whether a statement' \
                '; order parsed: errors are logged only. EE_DISPLAY_ERRORS=on to show them.' \
                'display_errors = Off' > "$GRAMMAR_INI"
            chmod 0644 "$GRAMMAR_INI"
            log "grammar: display_errors Off (errors are logged; EE_DISPLAY_ERRORS=on to show them)"
        fi
    elif ! is_off "${SCRAMBLE_GRAMMAR:-false}"; then
        die "SCRAMBLE_GRAMMAR=${SCRAMBLE_GRAMMAR} but this dialect has no scrambled grammar (baked without --build-arg SCRAMBLE_GRAMMAR, or a container first started without it)"
    fi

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
    # (the marker is concatenated, so source echoed as inline HTML, e.g. with
    # SCRAMBLE_OPEN_TAG=inert, never contains it)
    printf '<?php if (1 === 1) { echo "ee-dialect" . "-ok"; }\n' > "$pdir/vanilla.php"
    "$VANILLA_PHP" "$TRANSFORMER" "$pdir/vanilla.php" "$pdir/dialect.php" "$TOKEN_MAP" >/dev/null
    # (output captured first: `cmd | grep -q` under pipefail can misreport a match)
    vout="$("$BINDIR/php" -n "$pdir/vanilla.php" 2>&1 || true)"
    if grep -q ee-dialect-ok <<<"$vout"; then
        die "live interpreter accepts vanilla PHP"
    fi
    if [ "$("$BINDIR/php" -n "$pdir/dialect.php" 2>&1 || true)" != ee-dialect-ok ]; then
        die "live interpreter does not run code transformed with $TOKEN_MAP"
    fi
    if grep -q '^  "@grammar\.' "$TOKEN_MAP"; then
        # the grammar layer is live: the probe in the dialect's lexemes but
        # vanilla statement order is rejected
        "$VANILLA_PHP" -r '$m = json_decode(file_get_contents($argv[1]), true);
            foreach ($m as $k => $v) { if (str_starts_with($k, "@grammar.")) unset($m[$k]); }
            file_put_contents($argv[2], json_encode($m));' "$TOKEN_MAP" "$pdir/lexical.json"
        "$VANILLA_PHP" "$TRANSFORMER" "$pdir/vanilla.php" "$pdir/lexical.php" "$pdir/lexical.json" >/dev/null
        if grep -q ee-dialect-ok <<<"$("$BINDIR/php" -n "$pdir/lexical.php" 2>&1 || true)"; then
            die "live interpreter accepts the vanilla statement order (grammar scrambling not live)"
        fi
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
                if ($from === "?>" || str_starts_with($from, "<?")) continue;   // the tags are not in that table
                if (str_starts_with($from, "@grammar.")) continue;                // grammar choices are not lexemes
                $n++;
                if (strpos($bin, $to . "\0") === false) { fwrite(STDERR, "missing lexeme for $from\n"); exit(1); }
            }
            exit($n > 0 ? 0 : 1);' "$TOKEN_MAP" "$bin" \
            || die "$bin was not built for the dialect in $TOKEN_MAP"
    done
    # 1b. dialect material root-only (after the self-checks, which run as root
    #     with no unprivileged process yet, so each check reports its own reason)
    harden_dialect live
    log "scrambled interpreter active (CLI + Apache module): vanilla PHP rejected, dialect verified"
    if [ -f "$STATE/per-container-dialect.pending" ]; then
        mv -f "$STATE/per-container-dialect.pending" "$STATE/per-container-dialect"
    fi

    # 2. PHP library tree (PEAR / pecl) in the dialect
    refresh_phplib 1

    # 3. deep copy + transform the application (EE_APP_EXCLUDE: symlinked,
    #    never transformed; the transformer does not follow symlinks)
    copy_app
    "$VANILLA_PHP" "$TRANSFORMER" --dir "$SCRAMBLED_ROOT" "$TOKEN_MAP" php 2>&1 | sed 's/^/[encrypted-execution]   app: /' >&2
    log "app $APP_ROOT deep-copied to $SCRAMBLED_ROOT and transformed into the dialect"
    harden_served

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
    harden_dialect
fi
trap - ERR

# The seed determines the dialect: keep it out of the environment that Apache,
# PHP (getenv, phpinfo, $_SERVER) and their children inherit.
unset SCRAMBLE_SEED SCRAMBLE_GRAMMAR_SEED

# Transition alias for the retired ghcr.io/encrypted-execution/scrambled-php
# image, whose default command was `serve` (PHP's built-in server).
if [ "${1:-}" = serve ]; then
    shift
    set -- apache2-foreground "$@"
fi

exec docker-php-entrypoint "$@"
