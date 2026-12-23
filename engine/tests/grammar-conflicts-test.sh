#!/usr/bin/env bash
# Grammar scrambling: every dialect grammar a seed can produce is LALR(1)
# with PHP's own `%expect 0` (bison reports no shift/reduce or reduce/reduce
# conflict) and has no precedence-resolved conflict that vanilla PHP's grammar
# does not have (a conflict silently resolved by %left/%prec would be a
# potential change of meaning). The choice space is small enough to check
# EXHAUSTIVELY: every point (php-scrambler --grammar-index 0..N-1) is
# generated from the image's pristine grammar and run through the image's
# bison.
#
#   IMG=<image> [SHARD=k/n] [SAMPLE=count] engine/tests/grammar-conflicts-test.sh
#
#   SHARD=k/n    check only the indices i with i % n == k (parallel CI jobs)
#   SAMPLE=count check `count` random indices instead (quick check)
#
# Controls: the vanilla grammar passes; a known-conflicting order (if with the
# condition before the keyword, CKB, which collides with an expression
# statement starting with `(`) is detected -- so a pass means something.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
SHARD="${SHARD:-0/1}"
SAMPLE="${SAMPLE:-}"

out="$(docker run --rm --entrypoint bash -e SHARD="$SHARD" -e SAMPLE="$SAMPLE" "$IMG" -c '
set -u
SRC=/usr/local/src/encrypted-execution/php; P=Zend/zend_language_parser
check() { # label scrambler-args... -> "OK label" / "FAIL label: why"
    local label="$1"; shift
    local d; d="$(mktemp -d)"; mkdir -p "$d/Zend"
    cp "$SRC/$P.y.orig" "$d/Zend/zend_language_parser.y"
    if [ "$#" -gt 0 ] && ! php-scrambler --grammar-only --php-src "$d" "$@" 2>"$d/s.err" >/dev/null; then
        echo "FAIL $label: scrambler: $(tail -1 "$d/s.err")"; rm -rf "$d"; return
    fi
    if ! bison --report=state,solved -o "$d/p.c" "$d/Zend/zend_language_parser.y" 2>"$d/b.err"; then
        echo "FAIL $label: bison: $(grep -m1 conflicts "$d/b.err" || head -1 "$d/b.err")"; rm -rf "$d"; return
    fi
    new="$(grep "resolved as" "$d/p.output" | sed "s/^ *//" | sort -u | comm -13 "$SRC/$P.resolved.orig" - | head -1)"
    if [ -n "$new" ]; then echo "FAIL $label: new precedence-resolved conflict: $new"; else echo "OK $label"; fi
    rm -rf "$d"
}
export -f check; export SRC P
total="$(php-scrambler --grammar-space | head -1 | cut -d" " -f1)"
echo "SPACE $(php-scrambler --grammar-space | head -1)"
php-scrambler --grammar-space | tail -n +2 | sed "s/^/CONSTRUCT /"
# controls
check vanilla | sed "s/^/CONTROL-VANILLA /"
EE_GRAMMAR_EXPERIMENT=1 check if=CKB --grammar-choice "$(php-scrambler --grammar-space | tail -n +2 | awk "{split(\$2,a,\"=\"); printf \"%s%s=%s\", (NR>1?\",\":\"\"), \$1, (\$1==\"if\"?\"CKB\":a[2])}")" | sed "s/^/CONTROL-CONFLICT /"
k="${SHARD%/*}"; n="${SHARD#*/}"
if [ -n "$SAMPLE" ]; then
    shuf -i 0-$((total - 1)) -n "$SAMPLE"
else
    seq "$k" "$n" $((total - 1))
fi | xargs -P "$(nproc)" -I{} bash -c "check {} --grammar-index {}"
')"
printf '%s\n' "$out" | grep -E '^(SPACE|CONSTRUCT|CONTROL)' | sed 's/^/    /'
printf '%s\n' "$out" | grep '^FAIL' | head -20 | sed 's/^/    /'
ok="$(grep -c '^OK ' <<<"$out")"; bad="$(grep -c '^FAIL ' <<<"$out")"
if grep -q '^CONTROL-VANILLA OK vanilla' <<<"$out"; then pass "control: the vanilla grammar passes the check"
else fail "control: the vanilla grammar does not pass the check"; fi
if grep -q '^CONTROL-CONFLICT FAIL if=CKB: bison: .*conflicts' <<<"$out"; then pass "control: a conflicting grammar order (if=CKB) is detected"
else fail "control: the conflicting order if=CKB was not detected"; fi
if [ "$ok" -gt 0 ] && [ "$bad" -eq 0 ]; then
    if [ -n "$SAMPLE" ]; then what="a random sample"; else what="shard $SHARD of the whole space"; fi
    pass "$ok dialect grammars ($what): no conflict, no new precedence-resolved conflict"
else
    fail "$bad of $((ok + bad)) dialect grammars rejected (shard $SHARD${SAMPLE:+, sample $SAMPLE})"
fi
finish
