#!/usr/bin/env bash
# SCRAMBLE_OPEN_TAG is opt-in: with it OFF, this tree must produce exactly what
# the reference image (by default the published main image) produces. Same
# seed -> byte-identical token map, patched scanner and patched zend_API.c
# (php-scrambler), and byte-identical transformer output over a corpus
# (toy programs, the difftest corpus, PEAR). With it ON, the token map is the
# flag-off map plus exactly two entries ("<?php", "<?=").
#
#   IMG=<image under test> [REF_IMG=ghcr.io/encrypted-execution/php:8.5-apache] \
#       engine/tests/flag-off-identity-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
REF_IMG="${REF_IMG:-ghcr.io/encrypted-execution/php:8.5-apache}"
docker pull -q "$REF_IMG" >/dev/null 2>&1 || true
REF="$(mktemp -d)"
ref_c="$(docker create "$REF_IMG")"
docker cp -q "$ref_c:/usr/local/bin/php-scrambler" "$REF/php-scrambler"
docker cp -q "$ref_c:/usr/local/bin/ee-transform.php" "$REF/ee-transform.php"
docker rm -f "$ref_c" >/dev/null
chmod -R a+rX "$REF"
echo "reference: $REF_IMG ($(docker image inspect -f '{{join .RepoDigests " "}}' "$REF_IMG" 2>/dev/null))"

out="$(docker run --rm --entrypoint bash -v "$REF:/ref:ro" -v "$ENGINE_DIR:/engine:ro" "$IMG" -c '
set -u
SRC=/usr/local/src/encrypted-execution/php
fresh() { rm -rf "$1"; mkdir -p "$1/Zend"
          cp "$SRC/Zend/zend_language_scanner.l.orig" "$1/Zend/zend_language_scanner.l"
          cp "$SRC/Zend/zend_API.c.orig" "$1/Zend/zend_API.c"; }
for seed in s1 s2 s3 ci-seed-$RANDOM; do
  for f in all keywords keywords,operators syntax; do
    fresh /w/ref; fresh /w/new; fresh /w/ot
    SCRAMBLE_SEED=$seed /ref/php-scrambler --strict --php-src /w/ref --factors $f --out /w/ref.json 2>/dev/null
    SCRAMBLE_SEED=$seed php-scrambler --strict --php-src /w/new --factors $f --out /w/new.json 2>/dev/null
    SCRAMBLE_SEED=$seed php-scrambler --strict --php-src /w/ot --factors $f --out /w/ot.json --open-tag trap 2>/dev/null
    if cmp -s /w/ref.json /w/new.json && cmp -s /w/ref/Zend/zend_language_scanner.l /w/new/Zend/zend_language_scanner.l \
       && cmp -s /w/ref/Zend/zend_API.c /w/new/Zend/zend_API.c; then
      echo "OK scrambler seed=$seed factors=$f: map, scanner, zend_API.c identical"
    else echo "DIFF scrambler seed=$seed factors=$f"; fi
    if diff <(grep -v "^  \"<?" /w/ot.json | sed "s/,\$//") <(sed "s/,\$//" /w/new.json) >/dev/null \
       && [ "$(grep -c "^  \"<?" /w/ot.json)" = 2 ]; then
      echo "OK open-tag map seed=$seed factors=$f = flag-off map + 2 tags"
    else echo "DIFF open-tag map seed=$seed factors=$f"; fi
  done
done
# transformer: the same (flag-off) map, the reference and this transformer
mkdir -p /w/corpus; cp -a /engine/toy /engine/difftest/cases /usr/local/lib/php /w/corpus/
n=0; d=0
while IFS= read -r -d "" f; do
  n=$((n+1))
  php.vanilla /ref/ee-transform.php "$f" /w/a.out /w/new.json >/dev/null 2>&1
  php.vanilla /usr/local/bin/ee-transform.php "$f" /w/b.out /w/new.json >/dev/null 2>&1
  cmp -s /w/a.out /w/b.out || { d=$((d+1)); echo "DIFF transformer $f"; }
done < <(find /w/corpus -type f \( -name "*.php" -o -name "*.inc" \) -print0)
echo "transformer: $n files, $d differ"
')"
rm -rf "$REF"
printf '%s\n' "$out" | grep -v '^OK' | sed 's/^/    /'
ok="$(grep -c '^OK scrambler' <<<"$out")"; ot="$(grep -c '^OK open-tag' <<<"$out")"
if [ "$ok" -gt 0 ] && ! grep -q '^DIFF scrambler' <<<"$out"; then pass "flag off: php-scrambler output identical to the reference ($ok seed x factor combinations)"
else fail "flag off: php-scrambler output differs from the reference"; fi
if [ "$ot" -gt 0 ] && ! grep -q '^DIFF open-tag' <<<"$out"; then pass "flag on: token map = flag-off map + the two tags ($ot combinations)"
else fail "flag on: token map is not the flag-off map + the two tags"; fi
if grep -q '^transformer: [1-9][0-9]* files, 0 differ' <<<"$out"; then pass "flag off: transformer output identical to the reference ($(grep -o '[0-9]* files' <<<"$out"))"
else fail "flag off: transformer output differs from the reference"; fi
finish
