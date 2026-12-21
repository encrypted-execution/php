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

# DON'T clean PHAR arginfo files - they were already generated correctly
# during the initial build with vanilla PHP and don't need regeneration.
# The arginfo.h files are C headers that don't depend on PHP syntax.

# Touch stub files to ensure they're older than arginfo files
# This prevents make from trying to regenerate the arginfo files
echo "Updating timestamps to prevent arginfo regeneration..."
find ext/phar -name "*.stub.php" -type f -exec touch -t 197001010000 {} \; 2>/dev/null || true
find ext/phar -name "*_arginfo.h" -type f -exec touch {} \; 2>/dev/null || true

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

# NOTE: PHAR stub files don't need transformation because we prevent make from
# regenerating arginfo files (which were already correctly generated during the
# initial vanilla PHP build). The arginfo.h files are C headers that don't depend
# on PHP syntax, so they work fine with scrambled PHP.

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
