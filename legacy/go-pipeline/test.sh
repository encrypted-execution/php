#!/bin/bash
#
# Test script for Encrypted Execution PHP
# Tests both basic functionality and scrambled PHP
#

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "========================================"
echo "  Encrypted Execution PHP Test Suite"
echo "========================================"
echo

# Determine image tag
if [ -n "$1" ]; then
    IMAGE_TAG="$1"
else
    echo "$(date) Obtaining current git sha for tagging the docker image"
    IMAGE_TAG=$(git rev-parse --verify HEAD)
fi

IMAGE="ghcr.io/encrypted-execution/encrypted-php8.5-apache-debian:${IMAGE_TAG}"
# host port for the HTTP tests; optional CNAME_PREFIX names the containers
PORT="${PORT:-8080}"

echo "Using image: ${IMAGE}"

# Injection payload: never contains the literal marker, so the marker only
# appears in a response if PHP actually EXECUTED the injected code.
INJ_PAYLOAD='<?php echo "INJ" . "ECTED";'
INJ_MARKER='INJECTED'
inject_and_fetch() {  # $1=container  -> prints HTTP body of the injected file
    printf '%s\n' "$INJ_PAYLOAD" | docker exec -i "$1" sh -c 'cat > /var/www/html/evil.php'
    curl -s http://localhost:${PORT}/evil.php
}

# PEAR check: `pear version` and `pear list` must exit 0 with their expected output.
# Prints the failure reason and returns non-zero otherwise.
check_pear() {  # $1=container
    local out
    if ! out=$(docker exec "$1" pear version 2>&1); then
        echo "pear version exited non-zero:"; echo "$out" | head -5; return 1
    fi
    if ! grep -q "PEAR Version:" <<<"$out" || grep -qiE "Parse error|Fatal error" <<<"$out"; then
        echo "pear version output unexpected:"; echo "$out" | head -5; return 1
    fi
    if ! out=$(docker exec "$1" pear list 2>&1); then
        echo "pear list exited non-zero:"; echo "$out" | head -5; return 1
    fi
    if ! grep -q "INSTALLED PACKAGES" <<<"$out" || ! grep -qE "^PEAR +[0-9]" <<<"$out" \
        || grep -qiE "Parse error|Fatal error" <<<"$out"; then
        echo "pear list output unexpected:"; echo "$out" | head -5; return 1
    fi
}
echo

# Test 1: Run example app without scrambling
echo -e "${YELLOW}[TEST 1]${NC} Running demo app (no scrambling)..."
CONTAINER_ID=$(docker run -d ${CNAME_PREFIX:+--name ${CNAME_PREFIX}legacy-$RANDOM} -v $PWD/examples/simple-php-app:/vanilla-html -p ${PORT}:80 ${IMAGE})
echo "Container started: ${CONTAINER_ID:0:12}"

# Wait for container to be ready
echo "Waiting for Apache to start..."
sleep 5

# Test HTTP request
echo "Testing HTTP request to demo app..."
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:${PORT})

if [ "$HTTP_CODE" -eq 200 ]; then
    echo -e "${GREEN}✓${NC} Demo app responds with HTTP 200"
else
    echo -e "${RED}✗${NC} Demo app failed with HTTP $HTTP_CODE"
    docker logs $CONTAINER_ID
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
fi

# Test PHP version
echo "Checking PHP version..."
PHP_VERSION=$(docker exec $CONTAINER_ID php --version | head -n1)
echo "PHP Version: ${PHP_VERSION}"

if grep -q "PHP 8.5" <<<"$PHP_VERSION"; then
    echo -e "${GREEN}✓${NC} PHP 8.5 detected"
else
    echo -e "${RED}✗${NC} Unexpected PHP version"
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
fi

# Injection control: without scrambling, a dropped-in vanilla file DOES execute.
# Proves the Test 2 injection check is able to fail.
INJ_BODY=$(inject_and_fetch $CONTAINER_ID)
if grep -q "$INJ_MARKER" <<<"$INJ_BODY"; then
    echo -e "${GREEN}✓${NC} Control: injected vanilla PHP executes without scrambling"
else
    echo -e "${RED}✗${NC} Control: injected payload did not execute unscrambled (injection test not meaningful): $INJ_BODY"
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
fi

# PEAR control: works on the unscrambled image
if PEAR_ERR=$(check_pear $CONTAINER_ID); then
    echo -e "${GREEN}✓${NC} Control: PEAR works without scrambling (pear version, pear list)"
else
    echo -e "${RED}✗${NC} Control: PEAR broken without scrambling: $PEAR_ERR"
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
fi

# Cleanup test 1
docker stop $CONTAINER_ID >/dev/null
docker rm $CONTAINER_ID >/dev/null
echo -e "${GREEN}✓ Test 1 passed${NC}"
echo

# Test 2: Run with scrambling enabled
echo -e "${YELLOW}[TEST 2]${NC} Running with scrambling enabled..."
CONTAINER_ID=$(docker run -d ${CNAME_PREFIX:+--name ${CNAME_PREFIX}legacy-$RANDOM} -e SCRAMBLE_ON_START=true -v $PWD/examples/simple-php-app:/vanilla-html -p ${PORT}:80 ${IMAGE})
echo "Container started: ${CONTAINER_ID:0:12}"

echo "Waiting for PHP scrambling and recompilation (~100-300 seconds)..."
echo "Progress: "

# Monitor logs for completion (increased timeout for CI environments)
for i in {1..300}; do
    if docker logs $CONTAINER_ID 2>&1 | grep -q "AH00094: Command line"; then
        echo -e "\n${GREEN}✓${NC} Scrambling and recompilation complete"
        break
    fi
    echo -n "."
    sleep 1

    if [ $i -eq 300 ]; then
        echo -e "\n${RED}✗${NC} Timeout waiting for container to be ready (300 seconds)"
        docker logs $CONTAINER_ID
        docker stop $CONTAINER_ID >/dev/null
        docker rm $CONTAINER_ID >/dev/null
        exit 1
    fi
done

# Additional wait for Apache to fully start
sleep 5

# Test HTTP request with scrambled PHP
echo "Testing demo app with scrambled PHP..."
fail_test2() {
    echo -e "${RED}✗${NC} $1"
    docker logs $CONTAINER_ID 2>&1 | tail -60
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
}

BODY_FILE=$(mktemp)
HTTP_CODE=$(curl -s -o "$BODY_FILE" -w "%{http_code}" http://localhost:${PORT})

# HTTP 200 alone proves nothing: PHP parse errors are rendered with status 200.
if grep -qiE "Parse error|Fatal error" "$BODY_FILE"; then
    grep -iE "Parse error|Fatal error" "$BODY_FILE" | head -3
    fail_test2 "Demo app returned a PHP error under scrambled PHP"
fi
# The PHP version is printed by PHP code, so seeing it means the scrambled app executed
if ! grep -q "8\.5\." "$BODY_FILE"; then
    fail_test2 "Demo app output is missing PHP-generated content (phpversion())"
fi
rm -f "$BODY_FILE"

# The app source must actually have been transformed (not silently left vanilla)
if docker logs $CONTAINER_ID 2>&1 | grep -qiE "Failed to transform"; then
    fail_test2 "Entrypoint reported transform failures"
fi
if docker exec $CONTAINER_ID cat /var/www/html/index.php | cmp -s - examples/simple-php-app/index.php; then
    fail_test2 "/var/www/html/index.php is identical to the vanilla source (not scrambled)"
fi

if [ "$HTTP_CODE" -eq 200 ]; then
    echo -e "${GREEN}✓${NC} Demo app source scrambled and executes correctly under scrambled PHP (HTTP 200)"
else
    echo -e "${RED}✗${NC} Demo app failed with scrambled PHP (HTTP $HTTP_CODE)"
    docker logs $CONTAINER_ID
    docker stop $CONTAINER_ID >/dev/null
    docker rm $CONTAINER_ID >/dev/null
    exit 1
fi

# Verify scrambling by testing that regular PHP code is rejected
echo "Verifying PHP keyword scrambling..."
SCRAMBLE_TEST=$(docker exec $CONTAINER_ID php -r 'echo "test";' 2>&1 || true)

if grep -q "Parse error" <<<"$SCRAMBLE_TEST"; then
    echo -e "${GREEN}✓${NC} Scrambling verified: Regular PHP syntax rejected"
else
    echo "Output: $SCRAMBLE_TEST"
    fail_test2 "Scrambled php accepted vanilla PHP syntax"
fi

# Injection attack: a vanilla PHP file dropped into the docroot after startup
# (e.g. via an upload vuln) must NOT execute under scrambled PHP.
INJ_BODY=$(inject_and_fetch $CONTAINER_ID)
if grep -q "$INJ_MARKER" <<<"$INJ_BODY"; then
    fail_test2 "INJECTION EXECUTED under scrambled PHP"
fi
# Marker absence alone could mean the request never reached PHP; require the rejection itself
if ! grep -q "Parse error" <<<"$INJ_BODY"; then
    fail_test2 "Injected file was not rejected by the scrambled parser (no Parse error): $INJ_BODY"
fi
echo -e "${GREEN}✓${NC} Injected vanilla PHP rejected under scrambled PHP"
# ...while the legit app keeps working next to it
if curl -s http://localhost:${PORT}/ | grep -qiE "Parse error|Fatal error"; then
    fail_test2 "Demo app broke after injection attempt"
fi

# PEAR must work under scrambled PHP (its sources are transformed at startup)
echo "Testing PEAR functionality..."
if docker exec $CONTAINER_ID cmp -s /usr/local/lib/php/pearcmd.php /usr/local/lib/php/pearcmd.php.orig; then
    fail_test2 "pearcmd.php was not transformed (identical to vanilla .orig)"
fi
if PEAR_ERR=$(check_pear $CONTAINER_ID); then
    echo -e "${GREEN}✓${NC} PEAR works under scrambled PHP (pear version, pear list)"
else
    fail_test2 "PEAR broken under scrambled PHP: $PEAR_ERR"
fi

# Cleanup test 2
docker stop $CONTAINER_ID >/dev/null
docker rm $CONTAINER_ID >/dev/null
echo -e "${GREEN}✓ Test 2 passed${NC}"
echo

# Test 3: Interactive bash session (optional)
echo -e "${YELLOW}[TEST 3]${NC} Interactive session test"
echo "Starting container for interactive testing..."
CONTAINER_ID=$(docker run -d ${CNAME_PREFIX:+--name ${CNAME_PREFIX}legacy-$RANDOM} -v $PWD/examples/simple-php-app:/vanilla-html ${IMAGE} tail -f /dev/null)
echo "Container started: ${CONTAINER_ID:0:12}"

# Run some commands
echo "Testing PHP CLI..."
docker exec $CONTAINER_ID php -v >/dev/null
echo -e "${GREEN}✓${NC} PHP CLI works"

echo "Testing Apache status..."
docker exec $CONTAINER_ID apachectl -v >/dev/null
echo -e "${GREEN}✓${NC} Apache installed"

# Cleanup test 3
docker stop $CONTAINER_ID >/dev/null
docker rm $CONTAINER_ID >/dev/null
echo -e "${GREEN}✓ Test 3 passed${NC}"
echo

# Final summary
echo "========================================"
echo -e "${GREEN}  All Tests Passed! ✓${NC}"
echo "========================================"
echo
echo "Summary:"
echo "- Demo app runs successfully without scrambling"
echo "- PHP 8.5.2 version confirmed"
echo "- Scrambling and recompilation works (~100s)"
echo "- Demo app works with scrambled PHP"
echo "- Keyword scrambling verified"
echo "- PEAR functionality confirmed"
echo "- CLI and Apache operational"
echo
echo "Image: ${IMAGE}"
echo
