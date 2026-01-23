#!/bin/bash
# Runtime PHP Recompilation Script
# Performs incremental rebuild of PHP after token scrambling
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

PHP_SRC_PATH=${PHP_SRC_PATH:-/usr/src/php}
ENCRYPTED_EXECUTION_PATH=${ENCRYPTED_EXECUTION_PATH:-/usr/local/encrypted-execution}
DICT_FILE="/var/lib/encrypted-execution/token-map.json"

echo "=================================================="
echo "  PHP Encrypted Execution Recompilation"
echo "=================================================="
echo

# Check if PHP source exists
if [ ! -d "$PHP_SRC_PATH" ]; then
    echo "ERROR: PHP source not found at $PHP_SRC_PATH"
    exit 1
fi

# Check if tokens have been scrambled
if [ ! -f "$PHP_SRC_PATH/Zend/zend_language_scanner.l.orig" ]; then
    echo "WARNING: Original lex file not found - tokens may not be scrambled"
fi

cd "$PHP_SRC_PATH"

# Clean generated parser/scanner files to force regeneration
echo "Cleaning generated parser and scanner files..."
rm -f Zend/zend_language_scanner.c
rm -f Zend/zend_language_parser.c
rm -f Zend/zend_language_parser.h

# Clean PHAR arginfo files to force regeneration with scrambled PHP
echo "Cleaning PHAR arginfo files..."
rm -f ext/phar/*_arginfo.h
rm -f ext/phar/*_legacy_arginfo.h

# Remove any existing .vanilla backups from previous runs
echo "Removing old backup files..."
find ext/phar -name "*.vanilla" -type f -delete 2>/dev/null || true

# Regenerate parser and scanner from (scrambled) lex/yacc files
echo "Regenerating scanner and parser from scrambled tokens..."
cd Zend

# Generate scanner from .l file using re2c (PHP uses re2c, not flex!)
if command -v re2c > /dev/null; then
    echo "  Running re2c on zend_language_scanner.l..."
    # Use the same flags as PHP's Makefile
    re2c --case-inverted -cbdFt zend_language_scanner_defs.h -o zend_language_scanner.c zend_language_scanner.l
else
    echo "ERROR: re2c not found"
    exit 1
fi

# Generate parser from .y file
if command -v bison > /dev/null; then
    echo "  Running bison on zend_language_parser.y..."
    bison -y -d zend_language_parser.y -o zend_language_parser.c
elif command -v yacc > /dev/null; then
    echo "  Running yacc on zend_language_parser.y..."
    yacc -d zend_language_parser.y
    mv y.tab.c zend_language_parser.c
    mv y.tab.h zend_language_parser.h
else
    echo "ERROR: Neither bison nor yacc found"
    exit 1
fi

cd "$PHP_SRC_PATH"

# Transform PHAR build scripts to use scrambled keywords
if [ -f "$DICT_FILE" ]; then
    echo
    echo "Transforming PHAR build scripts for scrambled PHP..."

    phar_file_count=0
    phar_success_count=0

    # Find and transform all PHP files in ext/phar (including .stub.php files)
    while IFS= read -r phar_php_file; do
        if [ -f "$phar_php_file" ]; then
            phar_file_count=$((phar_file_count + 1))
            echo "  Processing: $phar_php_file"

            # Backup original
            if [ ! -f "$phar_php_file.vanilla" ]; then
                cp "$phar_php_file" "$phar_php_file.vanilla"
                echo "    Created backup: $phar_php_file.vanilla"
            fi

            # Transform using the dictionary
            transform_output=$(python3 /usr/local/bin/transform-php.py "$phar_php_file.vanilla" "$phar_php_file" "$DICT_FILE" 2>&1)
            if [ $? -eq 0 ]; then
                phar_success_count=$((phar_success_count + 1))
                echo "    ✓ Transformed successfully"
                # Show first line of transformed file for verification
                echo "    First line: $(head -1 "$phar_php_file")"
            else
                echo "    ✗ Transform failed: $transform_output"
                # Restore original on failure
                cp "$phar_php_file.vanilla" "$phar_php_file"
            fi
        fi
    done < <(find ext/phar \( -name "*.php" -o -name "*.stub.php" \) -type f 2>/dev/null)

    if [ $phar_file_count -gt 0 ]; then
        echo "✓ Transformed $phar_success_count/$phar_file_count PHAR build scripts"

        # Verify transformation by showing transformed content
        echo ""
        echo "Verifying phar_object.stub.php transformation:"
        echo "  Line 5 before transformation (from .vanilla):"
        sed -n '5p' ext/phar/phar_object.stub.php.vanilla 2>/dev/null || echo "    (no .vanilla file)"
        echo "  Line 5 after transformation:"
        sed -n '5p' ext/phar/phar_object.stub.php 2>/dev/null || echo "    (file not found)"
    fi
fi

# Perform incremental rebuild
echo
echo "Starting incremental PHP rebuild..."
echo "  (This should be fast since most files are already compiled)"
echo

# Run make with parallel jobs - this will be incremental
# PHAR scripts are now transformed and will work with scrambled PHP
make -j "$(nproc)"

# Install the recompiled PHP (skip PEAR to avoid chicken-egg problem)
echo
echo "Installing recompiled PHP..."
make install-cli install-build install-headers install-programs install-sapi || true

# Verify installation
echo
echo "Verifying installation..."
php --version

# Install PEAR with scrambled PHP
if [ -x "$ENCRYPTED_EXECUTION_PATH/install-pear-scrambled.sh" ]; then
    echo
    echo "Installing PEAR with scrambled PHP..."
    $ENCRYPTED_EXECUTION_PATH/install-pear-scrambled.sh
fi

echo
echo "=================================================="
echo "  Recompilation complete!"
echo "=================================================="
echo
echo "PHP has been recompiled with scrambled tokens."
echo "Only PHP code transformed with the matching token"
echo "dictionary can now be executed."
echo
