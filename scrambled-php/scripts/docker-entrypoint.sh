#!/usr/bin/env bash
# Drop-in entrypoint for scrambled-php.
#
# The application is mounted (read-only is fine) at /var/www/html. Then:
#
#   SCRAMBLE_ON_START is true (default; also when unset)
#       Deep-copy the app to /var/www/scrambled, transform every .php file in
#       place into THIS build's private dialect (using the vanilla interpreter
#       to tokenise correctly), then serve the copy with the scrambled
#       interpreter. The mounted source is never modified; injected vanilla PHP
#       cannot parse under the running dialect.
#
#   SCRAMBLE_ON_START is false
#       Serve /var/www/html directly with the vanilla interpreter, byte-for-byte
#       an ordinary php image, with NO injection protection. Logs a loud warning.
set -euo pipefail

APP_ROOT="${APP_ROOT:-/var/www/html}"
SCRAMBLED_ROOT="${SCRAMBLED_ROOT:-/var/www/scrambled}"
TOKEN_MAP="${TOKEN_MAP:-/var/lib/encrypted-execution/token-map.json}"
TRANSFORMER="${TRANSFORMER:-/usr/local/bin/ee-transform.php}"
VANILLA_PHP="${VANILLA_PHP:-/usr/local/bin/php.vanilla}"
SCRAMBLED_PHP="${SCRAMBLED_PHP:-/usr/local/bin/php}"
LISTEN="${LISTEN:-0.0.0.0:80}"

# Fail closed: only an explicit "off" value disables scrambling; unset, empty,
# or unrecognised values all keep it ON.
is_off() { case "${1:-}" in 0|false|FALSE|False|no|NO|off|OFF) return 0;; *) return 1;; esac; }

if ! is_off "${SCRAMBLE_ON_START:-true}"; then
    echo "[scrambled-php] scrambling ENABLED"
    rm -rf "$SCRAMBLED_ROOT"
    cp -a "$APP_ROOT" "$SCRAMBLED_ROOT"
    count=0
    while IFS= read -r -d '' f; do
        # vanilla interpreter tokenises the vanilla source; output is the dialect.
        "$VANILLA_PHP" "$TRANSFORMER" "$f" "$f" "$TOKEN_MAP" >/dev/null
        count=$((count + 1))
    done < <(find "$SCRAMBLED_ROOT" -type f -name '*.php' -print0)
    echo "[scrambled-php] transformed $count PHP file(s) into the build dialect"
    EE_DOCROOT="$SCRAMBLED_ROOT"
    EE_PHP="$SCRAMBLED_PHP"
else
    cat >&2 <<'WARN'
[scrambled-php] ********************************************************************
[scrambled-php] WARNING: scrambling DISABLED (SCRAMBLE_ON_START=false).
[scrambled-php] WARNING: serving with the VANILLA interpreter. There is NO injection
[scrambled-php] WARNING: protection: dropped-in vanilla PHP WILL execute.
[scrambled-php] WARNING: unset SCRAMBLE_ON_START (default: true) for production.
[scrambled-php] ********************************************************************
WARN
    echo "[scrambled-php] scrambling DISABLED; serving vanilla"
    EE_DOCROOT="$APP_ROOT"
    EE_PHP="$VANILLA_PHP"
fi
export EE_DOCROOT EE_PHP

case "${1:-serve}" in
    serve)
        echo "[scrambled-php] serving $EE_DOCROOT with $EE_PHP on $LISTEN"
        exec "$EE_PHP" -S "$LISTEN" -t "$EE_DOCROOT"
        ;;
    php)
        shift
        exec "$EE_PHP" "$@"
        ;;
    *)
        exec "$@"
        ;;
esac
