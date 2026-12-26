#!/usr/bin/env bash
# Differential run of PHP's own language tests, INSIDE the scrambled image:
#   docker run --rm -v "$PWD/difftest:/difftest:ro" -v "$OUT:/results" IMAGE /difftest/zend-diff.sh
# For each extracted .phpt case: run it under vanilla php (twice, to detect and
# exclude nondeterministic tests), then transform the whole test tree into the
# dialect and run it under the scrambled php AT THE SAME PATH. stdout, stderr
# and exit code must match. A second oracle compiles every case without running
# it and diffs the opcode dumps (catches miscompiles that output can't see).
# Results land in /results (summary.txt, mismatches-*.txt, raw outputs).
set -euo pipefail
DICT=/var/lib/encrypted-execution/token-map.json
T="${TRANSFORMER:-/usr/local/bin/ee-transform.php}"
D=/difftest
R=/results
JOBS="${JOBS:-$(nproc)}"
DIRS="${PHPT_DIRS:-Zend/tests tests/lang ext/tokenizer/tests}"
# the image's own php source tree (EE_PHP_SRC in the encrypted-execution images)
PHP_SRC="${EE_PHP_SRC:-/usr/src/php}"
# by-design divergences are listed per PHP minor version
PHP_MINOR="$(php.vanilla -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')"
W=/w
rm -rf "$W"; mkdir -p "$W" "$R"

echo "== extract phpt cases ($DIRS) =="
mkdir -p $W/base
for d in $DIRS; do mkdir -p "$W/base/$(dirname "$d")"; cp -a "$PHP_SRC/$d" "$W/base/$d"; done
php.vanilla $D/phpt-extract.php $W/base $W/list $DIRS 2> >(tee $R/extract.txt >&2)

run_phase() { # name php transform?
    rm -rf $W/t; cp -a $W/base $W/t
    if [ "$3" = 1 ]; then
        php.vanilla $T --dir $W/t $DICT php,inc > /dev/null 2>$R/transform-$1.txt || true
        tail -n +1 $R/transform-$1.txt | head -3
    fi
    echo "== run $1 ($(wc -l < $W/list) cases, $JOBS jobs) =="
    php.vanilla $D/difftest.php run --php "$2" --root $W/t --list $W/list --out $R/$1 --jobs "$JOBS" --timeout 30
}
run_phase v1 /usr/local/bin/php.vanilla 0
run_phase v2 /usr/local/bin/php.vanilla 0
run_phase s  /usr/local/bin/php 1

echo "== opcode dumps =="
# The wrapper is compiled (and dumped) too, so both spellings live at one path.
printf '<?php opcache_compile_file($argv[1]);\n' > $W/wrap.php
rm -rf $W/t; cp -a $W/base $W/t
php.vanilla $D/difftest.php opdump --php /usr/local/bin/php.vanilla --wrapper $W/wrap.php --root $W/t --list $W/list --out $R/opv --jobs "$JOBS"
php.vanilla $T --dir $W/t $DICT php,inc > /dev/null 2>&1 || true
php.vanilla $T $W/wrap.php $W/wrap.php $DICT >/dev/null
php.vanilla $D/difftest.php opdump --php /usr/local/bin/php --wrapper $W/wrap.php --root $W/t --list $W/list --out $R/ops --jobs "$JOBS"

{
echo "== flaky (vanilla run 1 vs run 2) =="
php.vanilla $D/difftest.php compare --a $R/v1 --b $R/v2 --list $W/list --report $R/flaky.txt || true
{ cut -f1 $R/flaky.txt; grep -v '^#' $D/zend-nondeterministic.txt | cut -f1; } | sort -u > $R/exclude.txt
echo "== RUNTIME DIFFERENTIAL (vanilla vs scrambled, flaky excluded) =="
php.vanilla $D/difftest.php compare --a $R/v1 --b $R/s --list $W/list --exclude $R/exclude.txt --report $R/mismatches-run.txt || true
echo "== OPCODE DIFFERENTIAL (vanilla vs scrambled compile) =="
php.vanilla $D/difftest.php compare --a $R/opv --b $R/ops --list $W/list --report $R/mismatches-opcodes.txt || true
} | tee $R/summary.txt
cp $W/list $R/list.txt

# Gate: every mismatch must be a documented, by-design divergence.
KNOWN="${KNOWN:-$D/zend-known-divergences-$PHP_MINOR.txt}"
[ -f "$KNOWN" ] || { echo "no known-divergence list $KNOWN for PHP $PHP_MINOR"; exit 1; }
{ sed 's/\t.*//; s/$/\trun/' $R/mismatches-run.txt; sed 's/\t.*//; s/$/\topcodes/' $R/mismatches-opcodes.txt; } | sort > $R/actual.txt
# secret open tags (SCRAMBLE_OPEN_TAG): plus their own by-design divergences
KNOWN_OT="${KNOWN_OPEN_TAG:-$D/zend-known-divergences-$PHP_MINOR-open-tag.txt}"
if grep -q '^  "<?php":' $DICT; then
    [ -f "$KNOWN_OT" ] || { echo "no open-tag known-divergence list $KNOWN_OT for PHP $PHP_MINOR"; exit 1; }
    echo "== dialect has secret open tags: adding $(grep -vc '^#' "$KNOWN_OT") divergences from $(basename "$KNOWN_OT") =="
else
    KNOWN_OT=/dev/null
fi
# grammar scrambling (SCRAMBLE_GRAMMAR): plus its own by-design divergences
KNOWN_GR="${KNOWN_GRAMMAR:-$D/zend-known-divergences-$PHP_MINOR-grammar.txt}"
if grep -q '^  "@grammar\.' $DICT; then
    [ -f "$KNOWN_GR" ] || { echo "no grammar known-divergence list $KNOWN_GR for PHP $PHP_MINOR"; exit 1; }
    echo "== dialect has a scrambled grammar: adding $(grep -vc '^#' "$KNOWN_GR") divergences from $(basename "$KNOWN_GR") =="
else
    KNOWN_GR=/dev/null
fi
cat "$KNOWN" "$KNOWN_OT" "$KNOWN_GR" | grep -v '^#' | cut -f1,2 | sort -u > $R/known.txt
comm -23 $R/actual.txt $R/known.txt > $R/unexpected.txt
comm -13 $R/actual.txt $R/known.txt > $R/stale.txt

# A small number of tests rewrite their own source at runtime. Their expected
# result depends on the dialect's spelling, so no static list can cover them.
# Accept such a mismatch only after independently reproducing its exact cause.
rm -f $R/self-rewrite-auto.txt
if [ -s $R/unexpected.txt ]; then
    while IFS=$'\t' read -r c kind; do
        if env R="$R" W="$W" D="$D" DICT="$DICT" "$D/self-rewrite-gate.sh" "$c" "$kind"; then
            printf '%s\t%s\n' "$c" "$kind" >> $R/self-rewrite-auto.txt
        else printf '%s\t%s\n' "$c" "$kind"; fi
    done < $R/unexpected.txt > $R/unexpected.tmp
    mv $R/unexpected.tmp $R/unexpected.txt
    [ -s $R/self-rewrite-auto.txt ] && echo "== self-rewritten source: mismatches reproduced byte-for-byte from the test's own filter: $(wc -l < $R/self-rewrite-auto.txt) ==" | tee -a $R/summary.txt
fi

rm -f $R/known-auto.txt
if [ "$KNOWN_GR" != /dev/null ] && [ -s $R/unexpected.txt ]; then
    # Mechanically (the set depends on the grammar seed, so a list cannot be
    # complete): a test whose source is a syntax error under vanilla PHP is a
    # syntax error in the dialect too, but its message differs. Either only
    # bison's ", expecting ..." suffix ("grammar-expected-set"), or the
    # transformer could not restructure invalid code and the dialect rejects
    # an earlier construct ("grammar-unparsed"). Accepted only if every line
    # that differs, on both sides, is a parse error message.
    perr() { # a b: every differing line is a parse error
        diff "$1" "$2" 2>/dev/null | grep '^[<>]' | grep -qv 'Parse error\|syntax error' && return 1
        grep -q 'Parse error\|syntax error' "$1"
    }
    same_or_absent() { { [ ! -e "$1" ] && [ ! -e "$2" ]; } || cmp -s "$1" "$2"; }
    same_or_perr() { same_or_absent "$1" "$2" || perr "$1" "$2"; }
    while IFS=$'\t' read -r c kind; do
        if [ "$kind" = run ]; then a=$R/v1; b=$R/s; else a=$R/opv; b=$R/ops; fi
        if perr "$a/$c.out" "$b/$c.out" && same_or_perr "$a/$c.err" "$b/$c.err" && same_or_absent "$a/$c.rc" "$b/$c.rc"; then
            printf '%s\t%s\n' "$c" "$kind" >> $R/known-auto.txt
        else printf '%s\t%s\n' "$c" "$kind"; fi
    done < $R/unexpected.txt > $R/unexpected.tmp
    mv $R/unexpected.tmp $R/unexpected.txt
    [ -s $R/known-auto.txt ] && echo "== grammar: vanilla syntax-error tests whose parse error message differs (not listed, checked line by line): $(wc -l < $R/known-auto.txt) ==" | tee -a $R/summary.txt
fi
echo "== known by-design divergences: $(wc -l < $R/known.txt); unexpected mismatches: $(wc -l < $R/unexpected.txt); listed-but-now-identical: $(wc -l < $R/stale.txt) ==" | tee -a $R/summary.txt
if [ -s $R/stale.txt ]; then echo "(info) listed divergences that no longer occur (flaky-excluded or fixed):"; cat $R/stale.txt; fi
if [ -s $R/unexpected.txt ]; then
    echo "UNEXPECTED mismatches (vanilla vs scrambled):"
    while IFS=$'\t' read -r c kind; do
        if [ "$kind" = run ]; then a=$R/v1; b=$R/s; else a=$R/opv; b=$R/ops; fi
        echo "--- $c ($kind)"; { diff "$a/$c.out" "$b/$c.out" || true; } > $W/d.txt; head -15 $W/d.txt
        { diff "$a/$c.err" "$b/$c.err" 2>/dev/null || true; } > $W/d.txt; head -5 $W/d.txt
    done < $R/unexpected.txt
    exit 1
fi
echo "RESULT: PHP language-test differential clean"
