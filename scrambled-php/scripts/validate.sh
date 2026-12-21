#!/usr/bin/env bash
# Validate that scrambling preserves behaviour: for every toy program, the
# output under the scrambled dialect must be byte-identical to vanilla PHP.
# Also asserts the negative property: the original (untransformed) source must
# NOT run under the scrambled interpreter (the dialect is actually enforced).
#
# Usage: scripts/validate.sh [factors] [seed]
#   factors: comma list of keywords,operators,symbols,syntax,all  (default: keywords)
#   seed:    optional seed for a reproducible dialect
#   IMG_VANILLA / IMG_SCRAMBLED env vars override the image tags.
set -uo pipefail
cd "$(dirname "$0")/.."

FACTORS="${1:-keywords}"
SEED="${2:-}"
IMG_VANILLA="${IMG_VANILLA:-scrambled-php:vanilla}"
IMG_SCRAMBLED="${IMG_SCRAMBLED:-scrambled-php:scrambled}"

echo "== build vanilla stage (cached after first run) =="
docker build -f docker/Dockerfile --target vanilla -t "$IMG_VANILLA" . || exit 1

echo "== build scrambled stage (factors=$FACTORS, seed='${SEED}') =="
build_args=(--build-arg "SCRAMBLE_FACTORS=$FACTORS")
[ -n "$SEED" ] && build_args+=(--build-arg "SCRAMBLE_SEED=$SEED")
docker build -f docker/Dockerfile --target scrambled "${build_args[@]}" -t "$IMG_SCRAMBLED" . || exit 1

echo
echo "== show a sample of the token map =="
docker run --rm "$IMG_SCRAMBLED" sh -c \
  'head -c 600 /var/lib/encrypted-execution/token-map.json; echo' || true
echo

PASS=0; FAIL=0
for f in toy/*.php; do
  name="$(basename "$f")"

  golden="$(docker run --rm -v "$PWD/toy:/toy:ro" "$IMG_VANILLA" php "/toy/$name" 2>&1)"

  scrambled="$(docker run --rm -v "$PWD/toy:/toy:ro" "$IMG_SCRAMBLED" bash -c '
      set -e
      php.vanilla /usr/local/bin/ee-transform.php "/toy/'"$name"'" /tmp/out.php \
          /var/lib/encrypted-execution/token-map.json >/dev/null
      php /tmp/out.php
  ' 2>&1)"

  if [ "$golden" = "$scrambled" ]; then
    echo "PASS  $name  (scrambled output byte-identical to vanilla)"
    PASS=$((PASS+1))
  else
    echo "FAIL  $name"
    echo "----- golden -----";    printf '%s\n' "$golden"
    echo "----- scrambled -----"; printf '%s\n' "$scrambled"
    FAIL=$((FAIL+1))
  fi

  # Negative control: the ORIGINAL source must fail to lint under the scrambled
  # interpreter (otherwise the dialect isn't actually enforced / injectable).
  if docker run --rm -v "$PWD/toy:/toy:ro" "$IMG_SCRAMBLED" php -l "/toy/$name" >/dev/null 2>&1; then
    if [ "$FACTORS" = "all" ]; then
      echo "FAIL  original $name still lints under scrambled php (dialect not enforced)"
      FAIL=$((FAIL+1))
    else
      echo "      note: original $name still lints under scrambled php (weak enforcement for factors=$FACTORS)"
    fi
  else
    echo "      ok:   original $name rejected by scrambled php (dialect enforced)"
  fi
done

# Injection test: a vanilla payload must EXECUTE under vanilla php (control,
# proves the test can fail) and must NOT execute under scrambled php.
# The payload never contains the literal marker, so only execution prints it.
PAYLOAD='<?php echo "INJ" . "ECTED";'
inj_vanilla="$(printf '%s' "$PAYLOAD" | docker run -i --rm "$IMG_VANILLA" sh -c 'cat > /tmp/evil.php; php /tmp/evil.php' 2>&1)"
inj_scrambled="$(printf '%s' "$PAYLOAD" | docker run -i --rm "$IMG_SCRAMBLED" sh -c 'cat > /tmp/evil.php; php /tmp/evil.php' 2>&1)"
if grep -q INJECTED <<<"$inj_vanilla"; then
  echo "PASS  control: injected payload executes under vanilla php"; PASS=$((PASS+1))
else
  echo "FAIL  control: payload did not execute under vanilla php: $inj_vanilla"; FAIL=$((FAIL+1))
fi
if grep -q INJECTED <<<"$inj_scrambled"; then
  echo "FAIL  INJECTION EXECUTED under scrambled php"; FAIL=$((FAIL+1))
elif ! grep -q "Parse error" <<<"$inj_scrambled"; then
  # absence of the marker alone could just mean php didn't run at all
  echo "FAIL  no parse error from scrambled php (did it run?): $inj_scrambled"; FAIL=$((FAIL+1))
else
  echo "PASS  injected payload rejected under scrambled php: $(printf '%s' "$inj_scrambled" | grep -m1 'Parse error')"; PASS=$((PASS+1))
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
