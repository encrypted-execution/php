#!/usr/bin/env bash
# SCRAMBLE_OPEN_TAG (opt-in secret open tags), through Apache (mod_php):
#
#   success   an app of mixed HTML/PHP templates (several blocks per file,
#             `<?=`, short `<?` tags, `<?PHP`, BOM, a file ending without
#             `?>`, an open tag at end of file, `?>` eating its newline before
#             header(), `<?php` inside strings / heredocs / comments) is
#             byte-identical (status + body) to the same app served
#             unscrambled, with short_open_tag On (the image default: no
#             php.ini) and Off; served files carry the dialect's tag
#   negative  a vanilla `<?php` / `<?=` file dropped into the docroot, and a
#             poisoned file reached through a local-file-inclusion bug, do not
#             run. true: ParseError "encrypted-execution: vanilla PHP open
#             tag" + one line in the Apache error log; inert: served verbatim
#             as HTML + the log line
#   control   the same LFI probe executes on an unscrambled container
#   cross     container A's transformed payload runs in A. In B (another
#             secret tag) it never runs: trapped as a vanilla short `<?` tag
#             with short_open_tag On, inline HTML (echoed) with it Off
#   headers   a comment on the open tag's line (`<?php /* Template Name: X */`)
#             is moved to its own line in the served file, so WordPress'
#             get_file_data() still finds the header; __LINE__, getLine() and
#             reflection lines stay exact (the pages above are byte-identical)
#   off       SCRAMBLE_OPEN_TAG unset (the default): no tag in the token map,
#             served files keep `<?php`, a vanilla payload is the usual Parse
#             error (not the trap)
#   fail-closed  SCRAMBLE_OPEN_TAG=true with a dialect that has no secret tag
#             (the image's baked one, built without the build arg) stops
#             the container
#
#   IMG=ghcr.io/encrypted-execution/php:8.5-apache engine/tests/open-tag-test.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
APP="$ENGINE_DIR/toy/opentag-app"
P=$PORT_BASE
MAP=/var/lib/encrypted-execution/token-map.json
TRAP='encrypted-execution: vanilla PHP open tag'
PAGES="index mixed short bom eoftag eoftag2 hdr xml hdrline hdrline2 hdreof"
ECHO_PAYLOAD='<?= "INJ" . "ECTED" ?>'
POISON='GET /<?php echo "INJ" . "ECTED"; ?> HTTP/1.1'
SOT_OFF="$(mktemp)"; printf 'short_open_tag=Off\n' > "$SOT_OFF"; chmod a+r "$SOT_OFF"
NOSHORT=(-v "$SOT_OFF:/usr/local/etc/php/conf.d/zz-short-open-tag-off.ini:ro")

# status + body of every page (error messages name the served path, which
# differs between the modes)
snapshot() { # port
    local p
    for p in $PAGES; do
        printf '=== %s.php ' "$p"
        curl -sS -o /tmp/ot-body.$$ -w '%{http_code}\n' "http://127.0.0.1:$1/$p.php"
        sed 's#/var/www/scrambled/#/var/www/html/#g' /tmp/ot-body.$$; echo
    done
    rm -f /tmp/ot-body.$$
}
body() { curl -s "http://127.0.0.1:$1/$2"; }
drop() { # container file content
    printf '%s\n' "$3" | docker exec -i "$CNAME_PREFIX$1" sh -c "cat > '$2'"
}
tags() { # container -> "open echo"
    docker exec "$CNAME_PREFIX$1" php.vanilla -r '$m = json_decode(file_get_contents($argv[1]), true); echo $m["<?php"] ?? "-", " ", $m["<?="] ?? "-";' "$MAP"
}

echo "== control: scrambling OFF (short_open_tag On, and Off) =="
start off $((P+0)) -e SCRAMBLE_ON_START=false -v "$APP:/var/www/html:ro" "$IMG"
start off0 $((P+1)) -e SCRAMBLE_ON_START=false "${NOSHORT[@]}" -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+0)) index.php off; wait_http $((P+1)) index.php off0
snap_off="$(snapshot $((P+0)))"; snap_off0="$(snapshot $((P+1)))"
drop off /tmp/poison.txt "$POISON"
ctl_lfi="$(body $((P+0)) 'lfi.php?f=/tmp/poison.txt')"
echo "    lfi of a poisoned file: $(head -c 120 <<<"$ctl_lfi")"

echo; echo "== SCRAMBLE_OPEN_TAG=true (container A) =="
start a $((P+2)) "${SHOW_ERRORS[@]}" -e SCRAMBLE_OPEN_TAG=true -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+2)) index.php a
snap_a="$(snapshot $((P+2)))"
tag_a="$(tags a)"
head_a="$(docker exec "${CNAME_PREFIX}a" head -c 40 /var/www/scrambled/lfi.php)"
# WordPress' get_file_data() header regex, on the served (transformed) files
wp_hdr="$(docker exec "${CNAME_PREFIX}a" php.vanilla -r '
    foreach (["hdrline" => "Template Name", "hdrline2" => "Plugin Name", "hdreof" => "Plugin Name"] as $f => $h) {
        $d = file_get_contents("/var/www/scrambled/$f.php", false, null, 0, 8192);
        preg_match("/^(?:[ \t]*<\?php)?[ \t\/*#@]*" . preg_quote($h, "/") . ":(.*)$/mi", $d, $m);
        echo "$f=", trim(preg_replace("/\s*(?:\*\/|\?>).*/", "", $m[1] ?? "")), ";";
    }')"
logs a | grep '^\[encrypted-execution\]' | grep -v '  build:' | sed 's/^/    [log] /'
echo "    secret tags (open, echo): $tag_a"
drop a /var/www/scrambled/evil.php "$PAYLOAD"
drop a /var/www/scrambled/evil-echo.php "$ECHO_PAYLOAD"
drop a /tmp/poison.txt "$POISON"
inj_body="$(body $((P+2)) evil.php)"
echo_body="$(body $((P+2)) evil-echo.php)"
lfi_body="$(body $((P+2)) 'lfi.php?f=/tmp/poison.txt')"
legit_after="$(snapshot $((P+2)))"
cli_l="$(drop a /tmp/evil.php "$PAYLOAD"; docker exec "${CNAME_PREFIX}a" php -l /tmp/evil.php 2>&1)"
# A's payload, transformed into A's dialect (so it carries A's tag)
pay_a="$(printf '%s\n' "$PAYLOAD" | docker exec -i "${CNAME_PREFIX}a" sh -c 'cat > /tmp/p.php &&
    php.vanilla /usr/local/bin/ee-transform.php /tmp/p.php /tmp/a.php '"$MAP"' >/dev/null && cat /tmp/a.php')"
drop a /var/www/scrambled/own.php "$pay_a"
own_a="$(body $((P+2)) own.php)"
sleep 1; log_a="$(logs a)"
echo "    evil.php: $(grep -o 'Parse error[^<]*<[^<]*' <<<"$inj_body" | head -1)"
echo "    log: $(grep -m1 "$TRAP" <<<"$log_a")"

echo; echo "== SCRAMBLE_OPEN_TAG=true, B (its own dialect) and C (its own, short_open_tag Off) =="
start b $((P+3)) "${SHOW_ERRORS[@]}" -e SCRAMBLE_OPEN_TAG=true -v "$APP:/var/www/html:ro" "$IMG"
start c $((P+4)) "${SHOW_ERRORS[@]}" -e SCRAMBLE_OPEN_TAG=true "${NOSHORT[@]}" -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+3)) index.php b; wait_http $((P+4)) index.php c
tag_b="$(tags b)"; tag_c="$(tags c)"
snap_c="$(snapshot $((P+4)))"
drop b /var/www/scrambled/from-a.php "$pay_a"; drop c /var/www/scrambled/from-a.php "$pay_a"
xb_body="$(body $((P+3)) from-a.php)"; xc_body="$(body $((P+4)) from-a.php)"
echo "    B tags: $tag_b; A's payload in B: $(head -c 100 <<<"$xb_body" | tr '\n' ' ')"
echo "    C tags: $tag_c; A's payload in C: $(head -c 100 <<<"$xc_body" | tr '\n' ' ')"

echo; echo "== SCRAMBLE_OPEN_TAG=inert =="
start inert $((P+5)) "${SHOW_ERRORS[@]}" -e SCRAMBLE_OPEN_TAG=inert -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+5)) index.php inert
snap_inert="$(snapshot $((P+5)))"
drop inert /var/www/scrambled/evil.php "$PAYLOAD"
in_body="$(body $((P+5)) evil.php)"
sleep 1; log_inert="$(logs inert)"
echo "    evil.php: $(head -c 80 <<<"$in_body")"
echo "    log: $(grep -m1 "$TRAP" <<<"$log_inert")"

echo; echo "== SCRAMBLE_OPEN_TAG unset (the default) =="
start dflt $((P+6)) "${SHOW_ERRORS[@]}" -v "$APP:/var/www/html:ro" "$IMG"
wait_http $((P+6)) index.php dflt
snap_dflt="$(snapshot $((P+6)))"
tag_dflt="$(tags dflt)"
head_dflt="$(docker exec "${CNAME_PREFIX}dflt" head -c 5 /var/www/scrambled/lfi.php)"
drop dflt /var/www/scrambled/evil.php "$PAYLOAD"
d_body="$(body $((P+6)) evil.php)"
echo "    evil.php: $(grep -o 'Parse error[^<]*<[^<]*' <<<"$d_body" | head -1)"

echo; echo "== fail closed: SCRAMBLE_OPEN_TAG=true with a dialect that has no secret tag =="
fc=skip
if docker run --rm --entrypoint sh "$IMG" -c "grep -q '\"<?php\":' $MAP"; then
    echo "    (skipped: this image's baked dialect has a secret tag)"
else
    fc_out="$(docker run --rm -e SCRAMBLE_DIALECT=baked -e SCRAMBLE_OPEN_TAG=true "$IMG" php -r 'echo 1;' 2>&1)"; fc=$?
    echo "    exit $fc: $(grep -m1 FATAL <<<"$fc_out")"
fi
rm -f "$SOT_OFF"

echo; echo "== results =="
# with a scrambled grammar (SCRAMBLE_GRAMMAR image) a syntax error's message
# differs from vanilla only in bison's ", expecting ..." suffix (the corpus
# has one deliberate syntax error, xml.php with short_open_tag On)
GRAMMAR=0
docker run --rm --entrypoint sh "$IMG" -c "grep -q '\"@grammar\\.' $MAP" && GRAMMAR=1
noexp() { if [ $GRAMMAR = 1 ]; then sed -E 's/, expecting &quot;[^&]*&quot;( or &quot;[^&]*&quot;)*//g'; else cat; fi; }
same() { # description a b
    set -- "$1" "$(noexp <<<"$2")" "$(noexp <<<"$3")"
    if [ "$2" = "$3" ] && grep -q '=== index.php 200' <<<"$3" && grep -q 'tail-no-close' <<<"$3"; then pass "$1"
    else fail "$1"; diff <(echo "$2") <(echo "$3") | head -30; fi
}
same "true: every page byte-identical (status + body) to unscrambled, short_open_tag On ($(grep -c '^=== ' <<<"$snap_a") pages)" "$snap_off" "$snap_a"
same "true: every page byte-identical to unscrambled, short_open_tag Off" "$snap_off0" "$snap_c"
same "inert: every page byte-identical to unscrambled" "$snap_off" "$snap_inert"
same "default (flag off): every page byte-identical to unscrambled" "$snap_off" "$snap_dflt"
if [ "$snap_off" != "$snap_off0" ]; then pass "the corpus does depend on short_open_tag (the Off run is a different test)"
else fail "short_open_tag On/Off gave the same pages"; fi
read -r open_a echo_a <<<"$tag_a"; read -r open_b _ <<<"$tag_b"; read -r open_c _ <<<"$tag_c"
if [[ "$open_a" == '<?'?* ]] && [[ "$echo_a" == '<?'?* ]] && [ "$open_a" != "$echo_a" ] \
        && [ "${head_a:0:${#open_a}}" = "$open_a" ] && ! grep -q '<?php' <<<"$head_a"; then
    pass "served files open with the dialect's secret tag ($open_a...), not <?php"
else fail "secret tag missing from the map or the served file ($tag_a / $head_a)"; fi
if [ "$wp_hdr" = "hdrline=Wide;hdrline2=Line Comment;hdreof=Eof;" ]; then
    pass "headers on the open tag's line are found by get_file_data()'s regex in the served files ($wp_hdr)"
else fail "header on the open tag's line not found in the served files: $wp_hdr"; fi
if [ "$open_a" != "$open_b" ] && [ "$open_a" != "$open_c" ] && [ "$open_b" != "$open_c" ]; then
    pass "every container has its own secret tag"
else fail "containers share a secret tag: $tag_a / $tag_b / $tag_c"; fi
if [ "$snap_a" = "$legit_after" ]; then pass "the app keeps serving identically next to the rejected injections"
else fail "app output changed after the injection attempts"; fi
if grep -q "$MARKER" <<<"$ctl_lfi"; then pass "control: a poisoned file runs through the LFI bug when unscrambled"
else fail "control: poisoned file did not run unscrambled: $ctl_lfi"; fi
trapped() { # description body tag file
    if ! grep -q "$MARKER" <<<"$2" && grep -q "Parse error</b>:  $TRAP &quot;$(sed 's/</\&lt;/' <<<"$3")&quot;" <<<"$2" \
            && grep -q "$TRAP \"$3\" in $4 on line 1 rejected" <<<"$log_a"; then
        pass "$1"
    else fail "$1: $(head -c 200 <<<"$2")"; fi
}
trapped "true: dropped vanilla <?php file trapped (ParseError + log line)" "$inj_body" '<?php' /var/www/scrambled/evil.php
trapped "true: dropped vanilla <?= file trapped (ParseError + log line)" "$echo_body" '<?=' /var/www/scrambled/evil-echo.php
trapped "true: poisoned file through the LFI bug trapped (ParseError + log line)" "$lfi_body" '<?php' /tmp/poison.txt
echo "    $(grep -m1 "$TRAP" <<<"$log_a")"
if grep -q "$TRAP" <<<"$cli_l"; then pass "true: php -l of a vanilla file reports the trap"
else fail "true: php -l: $cli_l"; fi
if grep -q "$MARKER" <<<"$own_a"; then pass "cross: A's transformed payload runs in A"
else fail "cross: A's payload did not run in A: $own_a"; fi
if ! grep -q "$MARKER" <<<"$xb_body" && grep -q "$TRAP &quot;&lt;?&quot;" <<<"$xb_body"; then
    pass "cross: A's payload in B (short_open_tag On) is trapped as a vanilla short tag"
else fail "cross: A's payload in B: $(head -c 200 <<<"$xb_body")"; fi
if ! grep -q "$MARKER" <<<"$xc_body" && [ "$xc_body" = "$pay_a" ]; then
    pass "cross: A's payload in C (short_open_tag Off) is inline HTML: echoed verbatim, not run"
else fail "cross: A's payload in C: $(head -c 200 <<<"$xc_body")"; fi
if [ "$in_body" = "$PAYLOAD" ] && grep -q "$TRAP \"<?php\" in /var/www/scrambled/evil.php on line 1 served as inline HTML" <<<"$log_inert"; then
    pass "inert: vanilla <?php file served verbatim as HTML (not run), and logged"
else fail "inert: body=$(head -c 120 <<<"$in_body") log=$(grep -m1 "$TRAP" <<<"$log_inert")"; fi
if [ "$tag_dflt" = "- -" ] && [ "$head_dflt" = '<?php' ] && grep -q 'Parse error' <<<"$d_body" \
        && ! grep -q "$TRAP" <<<"$d_body$(logs dflt)" && ! grep -q "$MARKER" <<<"$d_body"; then
    pass "default (flag off): no secret tag, served files keep <?php, vanilla payload is the usual Parse error"
else fail "default (flag off) changed: tags=$tag_dflt head=$head_dflt $(head -c 160 <<<"$d_body")"; fi
case "$fc" in
    skip) ;;
    0) fail "fail closed: SCRAMBLE_OPEN_TAG=true started with a dialect without a secret tag";;
    *) if grep -q 'no secret open tag' <<<"$fc_out"; then pass "fail closed: SCRAMBLE_OPEN_TAG=true with a tag-less dialect stops the container (exit $fc)"
       else fail "fail closed: wrong reason: $fc_out"; fi;;
esac
finish
