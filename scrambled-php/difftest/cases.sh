#!/usr/bin/env bash
# Regression corpus for the scrambled dialect. Runs INSIDE the scrambled image:
#   docker run --rm -v "$PWD/difftest:/difftest" IMAGE /difftest/cases.sh [--update]
#
# Every cases/NAME.php is run three ways, always at the same path /w/c/NAME.php
# (so __FILE__/__LINE__/error messages are comparable):
#   1. vanilla php on the original source        -> must equal NAME.expect
#   2. scrambled php on the transformed source   -> must equal NAME.expect
#      (or NAME.expect-scrambled, for documented intended divergences)
#   3. scrambled php on the UNtransformed source -> must NOT equal NAME.expect
#      (proves step 2 exercises the dialect; only checked when the symbols
#      factor is on, so that every statement is dialect-specific)
# .expect holds stdout, then stderr, then the exit code. Other files in cases/
# (e.g. *.inc fixtures) are copied and transformed alongside.
# --update rewrites every NAME.expect from the vanilla run (review the diff!).
set -uo pipefail
D=/difftest
DICT=/var/lib/encrypted-execution/token-map.json
T=/usr/local/bin/ee-transform.php
W=/w; C=$W/c
UPDATE=0; [ "${1:-}" = --update ] && UPDATE=1
rm -rf $W; mkdir -p $W
cp -a $D/cases $C
( cd $C && ls *.php ) > $W/list
fmt() { # resultdir case
    cat "$1/$2.out"; printf '\n--- stderr ---\n'; cat "$1/$2.err"; printf -- '--- exit %s' "$(cat "$1/$2.rc")"
}
php.vanilla $D/difftest.php run --php /usr/local/bin/php.vanilla --root $C --list $W/list --out $W/v --jobs "$(nproc)" --timeout 30
php.vanilla $D/difftest.php run --php /usr/local/bin/php --root $C --list $W/list --out $W/u --jobs "$(nproc)" --timeout 30
php.vanilla $T --dir $C $DICT php,inc >/dev/null 2>$W/transform.log || { cat $W/transform.log; exit 1; }
php.vanilla $D/difftest.php run --php /usr/local/bin/php --root $C --list $W/list --out $W/s --jobs "$(nproc)" --timeout 30
pass=0; fail=0
# check 3 needs a dialect where every program differs (symbols factor: `;`)
FULL=0; grep -q '"[;]":' $DICT && FULL=1
while read -r c; do
    n=${c%.php}
    if [ $UPDATE = 1 ]; then fmt $W/v "$c" > "$D/cases/$n.expect"; echo "updated $n.expect"; continue; fi
    exp="$D/cases/$n.expect"; exps="$exp"; ok=1
    if [ -f "$D/cases/$n.expect-scrambled" ]; then
        # intended divergences are spelled for the full dialect
        if [ $FULL = 1 ]; then exps="$D/cases/$n.expect-scrambled"; else echo "SKIP  $n (intended divergence; needs symbols factor)"; continue; fi
    fi
    if ! fmt $W/v "$c" | diff -u "$exp" - > $W/d.v; then echo "FAIL  $n: vanilla output != $n.expect (oracle drifted)"; head -30 $W/d.v; ok=0; fi
    if ! fmt $W/s "$c" | diff -u "$exps" - > $W/d.s; then echo "FAIL  $n: scrambled+transformed output differs"; head -40 $W/d.s; ok=0; fi
    if [ $FULL = 1 ] && fmt $W/u "$c" | cmp -s "$exp" -; then echo "FAIL  $n: untransformed source ran identically under scrambled php (dialect not exercised)"; ok=0; fi
    if [ $ok = 1 ]; then pass=$((pass+1)); echo "PASS  $n"; else fail=$((fail+1)); fi
done < $W/list
[ $UPDATE = 1 ] && exit 0
echo "RESULT: $pass passed, $fail failed (dialect regression corpus)"
[ $fail = 0 ]
