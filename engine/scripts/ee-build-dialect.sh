#!/usr/bin/env bash
# ee-build-dialect: generate a scrambled PHP dialect and build the interpreter
# that speaks it (CLI + Apache module), from the vanilla build tree kept in
# the image.
#
#   ee-build-dialect [--seed SEED] [--factors LIST]
#
# Steps (all-or-nothing; any failure exits non-zero and installs nothing):
#   1. reset the patched sources (scanner, zend_API.c) to their pristine copies
#   2. php-scrambler --strict: pick the dialect, patch the sources, write the
#      token map (strict: a missing patch site is fatal, never a partial dialect)
#   3. regenerate the scanner with PHP's own re2c invocation
#   4. incremental make: only the scanner and zend_API objects recompile, then
#      the CLI and libphp.so relink
#   5. install php.scrambled, libphp.so.scrambled and the token map, each via
#      a temp file + rename, so a half-written binary is never visible
set -euo pipefail

SRC="${EE_PHP_SRC:-/usr/local/src/encrypted-execution/php}"
STATE="${EE_STATE_DIR:-/var/lib/encrypted-execution}"
MODDIR="${EE_APACHE_MODDIR:-/usr/lib/apache2/modules}"
BINDIR="${EE_BINDIR:-/usr/local/bin}"
FACTORS="${SCRAMBLE_FACTORS:-all}"
SEED="${SCRAMBLE_SEED:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --seed) SEED="$2"; shift 2;;
        --factors) FACTORS="$2"; shift 2;;
        *) echo "ee-build-dialect: unknown argument $1" >&2; exit 2;;
    esac
done

cd "$SRC"
for f in Zend/zend_language_scanner.l Zend/zend_API.c; do
    [ -f "$f.orig" ] || { echo "ee-build-dialect: missing pristine $SRC/$f.orig" >&2; exit 1; }
    cp -p "$f.orig" "$f"
done

tmpmap="$(mktemp)"
trap 'rm -f "$tmpmap"' EXIT
php-scrambler --strict --php-src "$SRC" --factors "$FACTORS" \
    ${SEED:+--seed "$SEED"} --out "$tmpmap"

re2c --no-generation-date --case-inverted -cbdFt Zend/zend_language_scanner_defs.h \
    -oZend/zend_language_scanner.c Zend/zend_language_scanner.l
make -j"$(nproc)" >/dev/null

# Sanity: the freshly built CLI must REJECT vanilla PHP. If it does not, the
# dialect did not take and we refuse to install it.
# (keywords: if/echo, operators: ===, symbols: ( ) { } ;)
vout="$(sapi/cli/php -n -r 'if (1 === 1) { echo "vanilla-accepted"; }' 2>/dev/null || true)"
if grep -q vanilla-accepted <<<"$vout"; then
    echo "ee-build-dialect: built interpreter still accepts vanilla PHP; refusing to install" >&2
    exit 1
fi

mkdir -p "$STATE"
install -m 0755 sapi/cli/php "$BINDIR/.php.scrambled.tmp"
install -m 0644 libs/libphp.so "$MODDIR/.libphp.so.scrambled.tmp"
strip --strip-all "$BINDIR/.php.scrambled.tmp" "$MODDIR/.libphp.so.scrambled.tmp"
install -m 0644 "$tmpmap" "$STATE/.token-map.json.tmp"
mv -f "$BINDIR/.php.scrambled.tmp" "$BINDIR/php.scrambled"
mv -f "$MODDIR/.libphp.so.scrambled.tmp" "$MODDIR/libphp.so.scrambled"
mv -f "$STATE/.token-map.json.tmp" "$STATE/token-map.json"
echo "ee-build-dialect: installed $BINDIR/php.scrambled, $MODDIR/libphp.so.scrambled, $STATE/token-map.json"
