#!/bin/bash
# Docker Entrypoint for Encrypted Execution PHP
# Handles runtime token scrambling and PHP recompilation
# Copyright (c) 2026 Encrypted Execution

set -e

ENCRYPTED_EXECUTION_PATH=${ENCRYPTED_EXECUTION_PATH:-/usr/local/encrypted-execution}
SCRAMBLE_ON_START=${SCRAMBLE_ON_START:-false}

echo "========================================"
echo "  Encrypted Execution PHP Container"
echo "========================================"
echo

# Check if we should scramble tokens on container start
if [ "$SCRAMBLE_ON_START" = "true" ]; then
    echo "SCRAMBLE_ON_START is enabled"
    echo

    # Run token scrambler (using Go implementation with wrapper)
    if [ -x "$ENCRYPTED_EXECUTION_PATH/run-scrambler.sh" ]; then
        echo "Running Go-based token scrambler..."
        export PHP_SRC_PATH=${PHP_SRC_PATH:-/usr/src/php}
        $ENCRYPTED_EXECUTION_PATH/run-scrambler.sh
        echo

        # Recompile PHP with scrambled tokens
        if [ -x "$ENCRYPTED_EXECUTION_PATH/recompile-php.sh" ]; then
            echo "Recompiling PHP with scrambled tokens..."
            $ENCRYPTED_EXECUTION_PATH/recompile-php.sh
            echo
        else
            echo "WARNING: recompile-php.sh not found"
        fi
    elif [ -x "$ENCRYPTED_EXECUTION_PATH/scramble-tokens.sh" ]; then
        echo "WARNING: Using bash scrambler (not recommended for production)"
        echo "         The Go scrambler is preferred for proper context-aware replacement"
        $ENCRYPTED_EXECUTION_PATH/scramble-tokens.sh
        echo

        # Recompile PHP with scrambled tokens
        if [ -x "$ENCRYPTED_EXECUTION_PATH/recompile-php.sh" ]; then
            echo "Recompiling PHP with scrambled tokens..."
            $ENCRYPTED_EXECUTION_PATH/recompile-php.sh
            echo
        else
            echo "WARNING: recompile-php.sh not found"
        fi
    else
        echo "ERROR: No scrambler found (neither Go nor bash version)"
        exit 1
    fi

    echo "========================================"
    echo "  Encrypted Execution Enabled"
    echo "========================================"
    echo
    echo "Token dictionary: /var/lib/encrypted-execution/token-map.json"
    echo
    echo "To transform PHP code, use:"
    echo "  php /usr/local/encrypted-execution/transform-php.php -p /path/to/code"
    echo
else
    echo "SCRAMBLE_ON_START is disabled (using vanilla PHP)"
    echo
    echo "To enable encrypted execution, set:"
    echo "  docker run -e SCRAMBLE_ON_START=true ..."
    echo
fi

echo "Starting container..."
echo

# Execute the CMD
exec "$@"
