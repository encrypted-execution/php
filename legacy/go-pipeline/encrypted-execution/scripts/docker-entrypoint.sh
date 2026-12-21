#!/bin/bash
# Docker Entrypoint for Encrypted Execution PHP
# Handles runtime token scrambling and PHP recompilation
# Copyright (c) 2026 Encrypted Execution

set -e

ENCRYPTED_EXECUTION_PATH=${ENCRYPTED_EXECUTION_PATH:-/usr/local/encrypted-execution}
SCRAMBLE_ON_START=${SCRAMBLE_ON_START:-false}
DICT_FILE="/var/lib/encrypted-execution/token-map.json"
VANILLA_PHP="$ENCRYPTED_EXECUTION_PATH/vanilla/php"
VANILLA_TRANSFORMER="$ENCRYPTED_EXECUTION_PATH/vanilla/token-aware-transformer.php"

echo "========================================"
echo "  Encrypted Execution PHP Container"
echo "========================================"
echo
cat >&2 <<'DEPRECATION'
************************************************************************
* DEPRECATED: encrypted-php8.5-apache-debian (original Go scrambler).  *
* Known dialect bugs (e.g. Foo::class, keyword-named members) are NOT  *
* fixed here. Use ghcr.io/encrypted-execution/scrambled-php instead:   *
*   https://github.com/encrypted-execution/php#quick-start             *
************************************************************************
DEPRECATION
echo

# Copy vanilla files to working directory
echo "Copying application files from /vanilla-html to /var/www/html..."
if [ -d "/vanilla-html" ] && [ "$(ls -A /vanilla-html 2>/dev/null)" ]; then
    # Clear existing files in /var/www/html
    rm -rf /var/www/html/*

    # Deep copy files from /vanilla-html to /var/www/html
    cp -r /vanilla-html/. /var/www/html/

    # Set correct permissions
    chown -R www-data:www-data /var/www/html

    echo "✓ Copied $(find /var/www/html -type f | wc -l) files"
else
    echo "Note: /vanilla-html is empty or not mounted"
fi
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

    # Transform application PHP files to use scrambled keywords
    if [ -f "$DICT_FILE" ]; then
        echo "Transforming application PHP files..."
        echo "=================================================="

        file_count=0
        success_count=0

        # Find all PHP files in /var/www/html
        while IFS= read -r php_file; do
            if [ -f "$php_file" ]; then
                file_count=$((file_count + 1))

                # Backup original
                cp "$php_file" "$php_file.vanilla"

                # Transform using the token-aware dictionary transformer
                # Must run under the vanilla php snapshot: the installed php is now scrambled
                # and cannot parse the (vanilla) transformer source.
                if transform_err=$("$VANILLA_PHP" -n "$VANILLA_TRANSFORMER" "$php_file.vanilla" "$php_file" "$DICT_FILE" 2>&1 >/dev/null); then
                    success_count=$((success_count + 1))
                    # Don't leave a parseable-by-attacker vanilla copy in the docroot
                    rm -f "$php_file.vanilla"
                else
                    echo "  ERROR: Failed to transform $php_file"
                    echo "$transform_err" | sed 's/^/    /'
                    mv "$php_file.vanilla" "$php_file"
                fi
            fi
        done < <(find /var/www/html -name "*.php" -type f 2>/dev/null)

        if [ $file_count -gt 0 ]; then
            echo "✓ Transformed $success_count/$file_count PHP files in /var/www/html"
            if [ $success_count -ne $file_count ]; then
                # Fail closed: serving untransformed files under a scrambled php is broken
                # at best and silently unprotected at worst.
                echo "ERROR: $((file_count - success_count)) PHP file(s) failed to transform; refusing to start"
                exit 1
            fi
        else
            echo "Note: No PHP files found in /var/www/html"
        fi
        echo
    fi

    echo "========================================"
    echo "  Encrypted Execution Enabled"
    echo "========================================"
    echo
    echo "Token dictionary: $DICT_FILE"
    echo "Application files transformed and ready"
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
