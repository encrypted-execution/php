#!/usr/bin/env bash
# ee-build-dialect: generate a scrambled PHP dialect and build the interpreter
# that speaks it (CLI + Apache module), from the vanilla build tree kept in
# the image.
#
#   ee-build-dialect [--seed SEED] [--factors LIST] [--scanner-opt LEVEL]
#                    [--open-tag MODE] [--grammar on|off]
#
# The seed is best passed as SCRAMBLE_SEED in the environment (argv is
# world-readable through /proc/<pid>/cmdline).
#
# --open-tag (or SCRAMBLE_OPEN_TAG), opt-in, default off: also scramble the
# open tags (`<?php`, `<?=`, short `<?`) into secret per-dialect tags.
#   off  (default; also false/0/no/empty) the open tags stay vanilla
#   true (or trap) a vanilla open tag is a ParseError with a distinctive
#        "encrypted-execution: vanilla PHP open tag" message (logged)
#   inert          a vanilla open tag is inline HTML (echoed, never run),
#                  and the attempt is written to the error log
#
# --grammar (or SCRAMBLE_GRAMMAR), opt-in, default off: grammar scrambling.
# The dialect also gets its own statement structure (e.g. `if` written
# body-first), see engine/docs/grammar-scrambling.md: the scrambler rewrites
# Zend/zend_language_parser.y, bison regenerates the parser (it must report
# no conflict, PHP's grammar says %expect 0, and no precedence-resolved
# conflict that vanilla PHP does not have), and the parser object is rebuilt
# with the scanner. SCRAMBLE_GRAMMAR_SEED (tests) draws the grammar from its
# own seed instead of continuing the lexical one.
#
# --scanner-opt (or EE_SCANNER_OPT), e.g. O1: optimization level for the
# re2c-generated scanner object only, the critical path of the rebuild
# (PHP 8.5, arm64: -O2 6.2 s, -O1 2.7 s; lexing speed measured equal). The
# image build keeps PHP's own flags; the per-container rebuild at container
# start uses O1. Every other object keeps the official flags.
#
# Steps (all-or-nothing; any failure exits non-zero and installs nothing):
#   1. reset the patched sources (scanner, zend_API.c) to their pristine copies
#   2. php-scrambler --strict: pick the dialect, patch the sources, write the
#      token map (strict: a missing patch site is fatal, never a partial dialect)
#   3. regenerate the scanner with PHP's own re2c invocation
#   4. incremental make: only the scanner, zend_API and tokenizer objects
#      recompile (in parallel), then only the CLI and libphp.so relink (the
#      default target would also rebuild phar.phar by running the NEW,
#      scrambled CLI on vanilla build scripts)
#   5. install php.scrambled, libphp.so.scrambled and the token map, each via
#      a temp file + rename, so a half-written binary is never visible
#
# Dialect secrecy: everything that reveals the dialect is root-only, so the
# Apache workers (www-data) and any other unprivileged user cannot read it:
#   token map + state dir          0600 / 0700 root
#   build tree (patched scanner, objects, unstripped binaries)  dir 0700 root
#   libphp.so.scrambled            0600 root (Apache loads modules as root,
#                                  before it forks the www-data workers)
#   php.scrambled                  0711 root: execute-only. www-data can RUN
#                                  the CLI but not read it, and the kernel
#                                  marks a process whose binary it cannot read
#                                  non-dumpable, so /proc/<pid>/mem is closed too
set -euo pipefail
umask 077

SRC="${EE_PHP_SRC:-/usr/local/src/encrypted-execution/php}"
STATE="${EE_STATE_DIR:-/var/lib/encrypted-execution}"
MODDIR="${EE_APACHE_MODDIR:-/usr/lib/apache2/modules}"
BINDIR="${EE_BINDIR:-/usr/local/bin}"
FACTORS="${SCRAMBLE_FACTORS:-all}"
SEED="${SCRAMBLE_SEED:-}"
OPT="${EE_SCANNER_OPT:-}"
OPEN_TAG="${SCRAMBLE_OPEN_TAG:-}"
GRAMMAR="${SCRAMBLE_GRAMMAR:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --seed) SEED="$2"; shift 2;;
        --factors) FACTORS="$2"; shift 2;;
        --scanner-opt) OPT="$2"; shift 2;;
        --open-tag) OPEN_TAG="$2"; shift 2;;
        --grammar) GRAMMAR="$2"; shift 2;;
        *) echo "ee-build-dialect: unknown argument $1" >&2; exit 2;;
    esac
done

case "$OPEN_TAG" in
    ""|0|false|FALSE|False|no|NO|No|off|OFF|Off) OPEN_TAG=off;;
    1|true|TRUE|True|yes|YES|Yes|on|ON|On|trap) OPEN_TAG=trap;;
    inert) ;;
    *) echo "ee-build-dialect: SCRAMBLE_OPEN_TAG must be false, true (trap) or inert, not '$OPEN_TAG'" >&2; exit 2;;
esac

case "$GRAMMAR" in
    ""|0|false|FALSE|False|no|NO|No|off|OFF|Off) GRAMMAR=off;;
    1|true|TRUE|True|yes|YES|Yes|on|ON|On) GRAMMAR=on;;
    *) echo "ee-build-dialect: SCRAMBLE_GRAMMAR must be false or true, not '$GRAMMAR'" >&2; exit 2;;
esac

chown root:root "$SRC"; chmod 0700 "$SRC"
cd "$SRC"
for f in Zend/zend_language_scanner.l Zend/zend_API.c; do
    [ -f "$f.orig" ] || { echo "ee-build-dialect: missing pristine $SRC/$f.orig" >&2; exit 1; }
    cp -p "$f.orig" "$f"
done
# the grammar and the parser generated from it (pristine copies are kept
# since grammar scrambling exists; with it off, a parser left by an earlier
# grammar-scrambled build of this tree is put back to vanilla)
P=Zend/zend_language_parser
parser_dirty=0
if [ -f "$P.y.orig" ]; then
    cp -p "$P.y.orig" "$P.y"
    if ! cmp -s "$P.c" "$P.c.orig" || ! cmp -s "$P.h" "$P.h.orig"; then
        cp -p "$P.c.orig" "$P.c"; cp -p "$P.h.orig" "$P.h"; parser_dirty=1
    fi
elif [ "$GRAMMAR" = on ]; then
    echo "ee-build-dialect: missing pristine $SRC/$P.y.orig (image predates grammar scrambling)" >&2; exit 1
fi

tmpmap="$(mktemp)"
trap 'rm -f "$tmpmap"' EXIT
# the seed goes through the environment, not argv (/proc/<pid>/cmdline is
# world-readable)
otarg=(); [ "$OPEN_TAG" = off ] || otarg=(--open-tag "$OPEN_TAG")
[ "$GRAMMAR" = off ] || otarg+=(--grammar)
SCRAMBLE_SEED="$SEED" php-scrambler --strict --php-src "$SRC" --factors "$FACTORS" --out "$tmpmap" "${otarg[@]}"

if [ "$GRAMMAR" = on ]; then
    # regenerate the parser exactly as PHP's Makefile does (bison -Wall -v -d,
    # then `ZEND_API zendparse` in the header). %expect 0: any conflict fails.
    bison -Wall --report=state,solved -d "$P.y" -o "$P.c" 2>"$tmpmap.bison" \
        || { echo "ee-build-dialect: bison rejected the dialect grammar:" >&2; cat "$tmpmap.bison" >&2; exit 1; }
    sed -e 's,^int zendparse\(.*\),ZEND_API int zendparse\1,g' < "$P.c" > "$P.c.tmp" && mv "$P.c.tmp" "$P.c"
    # same tokens (the grammar adds none): the token enum of the regenerated
    # header is the vanilla one, and every other object keeps the vanilla
    # header (only the parser object changes)
    tokens() { sed -n '/^  enum zendtokentype/,/^  };/p' "$1"; }
    if [ -z "$(tokens "$P.h.orig")" ] || [ "$(tokens "$P.h")" != "$(tokens "$P.h.orig")" ]; then
        echo "ee-build-dialect: dialect grammar changed the token numbers in $P.h" >&2; exit 1
    fi
    cp -p "$P.h.orig" "$P.h"
    # no conflict silently resolved by precedence that vanilla PHP does not have
    grep 'resolved as' "$P.output" | sed 's/^ *//' | sort -u > "$tmpmap.resolved"
    if [ -n "$(comm -13 "$P.resolved.orig" "$tmpmap.resolved")" ]; then
        echo "ee-build-dialect: new precedence-resolved conflicts in the dialect grammar:" >&2
        comm -13 "$P.resolved.orig" "$tmpmap.resolved" | head >&2; exit 1
    fi
    rm -f "$tmpmap.bison" "$tmpmap.resolved"
    # vanilla timestamps on .y/.c/.h, so make neither runs bison again nor
    # rebuilds the objects that include the header; the parser object itself
    # is removed below and rebuilt
    touch -r "$P.y.orig" "$P.y"; touch -r "$P.c.orig" "$P.c"
    parser_dirty=1
fi

re2c --no-generation-date --case-inverted -cbdFt Zend/zend_language_scanner_defs.h \
    -oZend/zend_language_scanner.c Zend/zend_language_scanner.l
log="$(mktemp)"
trap 'rm -f "$tmpmap" "$log"' EXIT
build() { # make args...: quiet unless it fails
    if ! make -j"$(nproc)" "$@" >>"$log" 2>&1; then
        echo "ee-build-dialect: make $* failed:" >&2; tail -40 "$log" >&2; return 1
    fi
}
[ "$parser_dirty" = 0 ] || rm -f "$P.lo" "$P.o" Zend/.libs/zend_language_parser.o
parser=()
[ "$parser_dirty" = 0 ] || parser=("$P.lo")
build Zend/zend_language_scanner.lo ${OPT:+EXTRA_CFLAGS=-"$OPT"} & scanner=$!
build Zend/zend_API.lo ext/tokenizer/tokenizer.lo "${parser[@]}" & others=$!
wait "$scanner"; wait "$others"
build sapi/cli/php libphp.la

# Sanity: the freshly built CLI must REJECT vanilla PHP. If it does not, the
# dialect did not take and we refuse to install it.
# (keywords: if/echo, operators: ===, symbols: ( ) { } ;)
vout="$(sapi/cli/php -n -r 'if (1 === 1) { echo "vanilla-accepted"; }' 2>/dev/null || true)"
if grep -q vanilla-accepted <<<"$vout"; then
    echo "ee-build-dialect: built interpreter still accepts vanilla PHP; refusing to install" >&2
    exit 1
fi
if [ "$OPEN_TAG" != off ]; then
    # the vanilla open tag must never reach the scripting state (the code
    # after it needs no dialect lexeme: `$x` `[` `]` `.` are not scrambled)
    printf '<?php\n$x["a"] . "vanilla-tag-accepted"' > "$tmpmap.probe"
    vout="$(sapi/cli/php -n -d display_errors=1 -d log_errors=0 "$tmpmap.probe" 2>"$tmpmap.err" || true)"
    verr="$(cat "$tmpmap.err")"; rm -f "$tmpmap.probe" "$tmpmap.err"
    if [ "$OPEN_TAG" = trap ] && ! grep -q 'encrypted-execution: vanilla PHP open tag' <<<"$vout$verr"; then
        echo "ee-build-dialect: vanilla open tag not trapped: $vout $verr" >&2; exit 1
    fi
    if [ "$OPEN_TAG" = inert ] && { [ "$vout" != "$(printf '<?php\n$x["a"] . "vanilla-tag-accepted"')" ] ||
            ! grep -q 'encrypted-execution: vanilla PHP open tag' <<<"$verr"; }; then
        echo "ee-build-dialect: vanilla open tag not inert: $vout $verr" >&2; exit 1
    fi
fi

if [ "$GRAMMAR" = on ]; then
    # the grammar must be live: a probe in the dialect's LEXEMES but vanilla
    # STATEMENT ORDER is rejected, the same probe fully transformed runs
    printf '<?php if (1) { echo "ee-gr" . "ammar-ok"; }\n' > "$tmpmap.g.php"
    php.vanilla -r '$m = json_decode(file_get_contents($argv[1]), true);
        foreach ($m as $k => $v) { if (str_starts_with($k, "@grammar.")) unset($m[$k]); }
        file_put_contents($argv[2], json_encode($m));' "$tmpmap" "$tmpmap.lex.json"
    ee_transform() { php.vanilla /usr/local/bin/ee-transform.php "$@" >/dev/null; }
    ee_transform "$tmpmap.g.php" "$tmpmap.lex.php" "$tmpmap.lex.json"
    ee_transform "$tmpmap.g.php" "$tmpmap.full.php" "$tmpmap"
    lex="$(sapi/cli/php -n "$tmpmap.lex.php" 2>&1 || true)"
    full="$(sapi/cli/php -n "$tmpmap.full.php" 2>&1 || true)"
    rm -f "$tmpmap".g.php "$tmpmap".lex.* "$tmpmap".full.php
    if grep -q ee-grammar-ok <<<"$lex"; then
        echo "ee-build-dialect: vanilla statement order accepted: grammar scrambling did not take" >&2; exit 1
    fi
    if [ "$full" != ee-grammar-ok ]; then
        echo "ee-build-dialect: transformed probe does not run under the dialect grammar: $full" >&2; exit 1
    fi
fi

mkdir -p "$STATE"
chown root:root "$STATE"; chmod 0700 "$STATE"
install -o root -g root -m 0700 sapi/cli/php "$BINDIR/.php.scrambled.tmp"
install -o root -g root -m 0600 libs/libphp.so "$MODDIR/.libphp.so.scrambled.tmp"
strip --strip-all "$BINDIR/.php.scrambled.tmp" "$MODDIR/.libphp.so.scrambled.tmp"
chmod 0711 "$BINDIR/.php.scrambled.tmp"
install -o root -g root -m 0600 "$tmpmap" "$STATE/.token-map.json.tmp"
mv -f "$BINDIR/.php.scrambled.tmp" "$BINDIR/php.scrambled"
mv -f "$MODDIR/.libphp.so.scrambled.tmp" "$MODDIR/libphp.so.scrambled"
mv -f "$STATE/.token-map.json.tmp" "$STATE/token-map.json"
echo "ee-build-dialect: installed $BINDIR/php.scrambled, $MODDIR/libphp.so.scrambled, $STATE/token-map.json"
