#!/usr/bin/env bash
# Compile-level differential over a real-world PHP tree (WordPress core,
# plugins, themes), INSIDE the scrambled image:
#   docker run --rm -v "$PWD/difftest:/difftest:ro" -v SRC:/corpus:ro -v OUT:/results IMAGE /difftest/corpus-diff.sh
# (CORPUS=/usr/src/wordpress checks the WordPress core baked into the image.)
# Exits 1 on any lint regression or opcode mismatch.
# For every .php file under /corpus:
#   lint   : if `php.vanilla -l` accepts the original, the scrambled `php -l`
#            must accept the transformed file;
#   opcodes: the opcode dump of the transformed file compiled by the scrambled
#            php must be IDENTICAL to the dump of the original compiled by
#            vanilla php (same path, so file names/lines must match too). This
#            catches silent miscompiles a lint pass cannot (e.g. a keyword-named
#            method renamed to the scrambled lexeme).
set -euo pipefail
DICT=/var/lib/encrypted-execution/token-map.json
T="${TRANSFORMER:-/usr/local/bin/ee-transform.php}"
D=/difftest; OUT=/results; W=/w; R=$W/r   # work inside the container (bind mounts are slow)
JOBS="${JOBS:-$(nproc)}"
rm -rf $W; mkdir -p $W $R $OUT
cp -a "${CORPUS:-/corpus}" $W/t
( cd $W/t && find . -name '*.php' -type f | sed 's|^\./||' | sort ) > $W/list
echo "== $(wc -l < $W/list) PHP files =="
printf '<?php opcache_compile_file($argv[1]);\n' > $W/wrap.php

lint() { # php outfile
    ( cd $W/t && xargs -P "$JOBS" -I{} sh -c '"$0" -n -l "$1" >/dev/null 2>&1 && echo "$1"; exit 0' "$1" {} < $W/list | sort > "$2" )
}
lint /usr/local/bin/php.vanilla $R/lint-ok-vanilla.txt
php.vanilla $D/difftest.php opdump --php /usr/local/bin/php.vanilla --wrapper $W/wrap.php --root $W/t --list $W/list --out $R/opv --jobs "$JOBS"
php.vanilla $T --dir $W/t $DICT 2>&1 | tail -5
php.vanilla $T $W/wrap.php $W/wrap.php $DICT >/dev/null
lint /usr/local/bin/php $R/lint-ok-scrambled.txt
php.vanilla $D/difftest.php opdump --php /usr/local/bin/php --wrapper $W/wrap.php --root $W/t --list $W/list --out $R/ops --jobs "$JOBS"
comm -23 $R/lint-ok-vanilla.txt $R/lint-ok-scrambled.txt > $R/lint-regressions.txt || true
{
echo "== LINT: vanilla accepts $(wc -l < $R/lint-ok-vanilla.txt)/$(wc -l < $W/list); of those, scrambled rejects $(wc -l < $R/lint-regressions.txt) after transform =="
echo "== OPCODE DIFFERENTIAL =="
php.vanilla $D/difftest.php compare --a $R/opv --b $R/ops --list $W/list --report $R/mismatches-opcodes.txt || true
} | tee $R/summary.txt
cp $W/list $R/list.txt
# export the summary, lists and the diff of every mismatching file
cp $R/*.txt $OUT/
: > $OUT/opcode-diffs.txt
lineonly=0
while read -r c; do
    diff "$R/opv/$c.out" "$R/ops/$c.out" > $W/d.txt || true
    # line-number-only drift: the only differing lines are "; file:FIRST-LAST" headers
    grep -qv ':[0-9]*-[0-9]*$' < <(grep '^[<>]' $W/d.txt) || lineonly=$((lineonly+1))
    { echo "=== $c"; head -20 $W/d.txt; } >> $OUT/opcode-diffs.txt
done < <(cut -f1 $R/mismatches-opcodes.txt)
echo "   of the opcode mismatches, $lineonly differ ONLY in line numbers" | tee -a $R/summary.txt $OUT/summary.txt
if [ -s $R/lint-regressions.txt ] || [ -s $R/mismatches-opcodes.txt ]; then
    head -50 $OUT/opcode-diffs.txt; head -20 $R/lint-regressions.txt
    exit 1
fi
echo "RESULT: compile differential clean ($(wc -l < $W/list) files)"
