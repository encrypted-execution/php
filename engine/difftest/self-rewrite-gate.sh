#!/usr/bin/env bash
# Accept a differential mismatch only when it is exactly caused by a php-src
# test rewriting its own, already transformed source. Called by zend-diff.sh
# with the result directories in R/W/D and the dialect map in DICT.
#
# bug78406 includes __FILE__ through a filter that replaces "bug" with
# "feature". If a dialect lexeme contains "bug", that second include is
# observably different from vanilla PHP. Reproduce the filtered include in a
# fresh process and require its stdout, stderr and exit status to account for
# every byte of the actual mismatch. Nothing is blanket-ignored: a parser bug,
# a different output, or a missing lexical collision still fails the gate.
set -euo pipefail
: "${R:?}" "${W:?}" "${D:?}" "${DICT:?}"
C="${1:?case}" KIND="${2:?kind}"

[ "$C" = Zend/tests/bug78406.php ] && [ "$KIND" = run ] || exit 1

# The by-design divergence exists only for a dialect that this filter changes.
php.vanilla -r '$m = json_decode(file_get_contents($argv[1]), true);
    foreach ($m as $v) if (is_string($v) && str_contains($v, "bug")) exit(0);
    exit(1);' "$DICT" || exit 1

# Guard the known upstream result and require a parse error in the scrambled
# run. The latter also ensures the filtered copy below fails before it could
# recursively include itself when run in a fresh process.
[ "$(cat "$R/v1/$C.out")" = "$(printf 'bug\nfeature')" ] || exit 1
[ ! -s "$R/v1/$C.err" ] || exit 1
[ "$(cat "$R/v1/$C.rc")" = 0 ] || exit 1
grep -q 'Parse error: syntax error' "$R/s/$C.out" "$R/s/$C.err" || exit 1

SRC="$W/t/$C"
BACKUP="$W/self-rewrite-original.php"
LIST="$W/self-rewrite.list"
cp -p "$SRC" "$BACKUP"
restore() { mv -f "$BACKUP" "$SRC"; }
trap restore EXIT HUP INT TERM

# Apply the test's own filter to its transformed source, at the same path.
php.vanilla -r 'file_put_contents($argv[1],
    str_replace("bug", "feature", file_get_contents($argv[1])));' "$SRC"
printf '%s\n' "$C" > "$LIST"
rm -rf "$R/self-rewrite"
php.vanilla "$D/difftest.php" run --php /usr/local/bin/php --root "$W/t" \
    --list "$LIST" --out "$R/self-rewrite" --jobs 1 --timeout 30 >/dev/null
restore
trap - EXIT HUP INT TERM

# The original run's first include prints "bug" before the filtered second
# include runs. Everything after that must be the fresh filtered run, exactly.
{ printf 'bug\n'; cat "$R/self-rewrite/$C.out"; } > "$W/self-rewrite.expected.out"
cmp -s "$W/self-rewrite.expected.out" "$R/s/$C.out" || exit 1
cmp -s "$R/self-rewrite/$C.err" "$R/s/$C.err" || exit 1
cmp -s "$R/self-rewrite/$C.rc" "$R/s/$C.rc" || exit 1
