#!/bin/bash
# Wrapper script for php-scrambler to ensure clean execution
# Copyright (c) 2026 Encrypted Execution

set -euo pipefail

PHP_SRC_PATH=${PHP_SRC_PATH:-/usr/src/php}
DICT_FILE="/var/lib/encrypted-execution/token-map.json"
LEX_FILE="$PHP_SRC_PATH/Zend/zend_language_scanner.l"
YACC_FILE="$PHP_SRC_PATH/Zend/zend_language_parser.y"

echo "PHP Token Scrambler"
echo "==================="
echo

# Ensure directory exists
mkdir -p "$(dirname "$DICT_FILE")"

# Check if we need to restore original files
if [ ! -f "$LEX_FILE.pristine" ]; then
    echo "Saving pristine copies of lex/yacc files..."
    cp "$LEX_FILE" "$LEX_FILE.pristine"
    cp "$YACC_FILE" "$YACC_FILE.pristine"
fi

# For lexer patching approach, we need:
# 1. Dictionary with keyword AND symbol scrambling
# 2. Scrambled lexer for keywords + patched for symbols
# 3. Pristine parser (expects original symbols like ';')

# Always restore from pristine before scrambling
echo "Restoring pristine lex/yacc files..."
cp "$LEX_FILE.pristine" "$LEX_FILE"
cp "$YACC_FILE.pristine" "$YACC_FILE"

# Run the scrambler with symbol scrambling to generate dictionary and scramble keywords
echo "Running scrambler with symbol scrambling enabled..."
if [ -f "$DICT_FILE" ]; then
    echo "  Using existing dictionary: $DICT_FILE"
    /usr/local/bin/php-scrambler --dict="$DICT_FILE" --chars
else
    echo "  Generating new dictionary with symbols"
    /usr/local/bin/php-scrambler --chars
fi

# The scrambler modified BOTH lexer (keywords + symbols) and parser (symbols)
# For lexer patching to work:
# - Keep the scrambled lexer (has scrambled keywords)
# - Restore pristine parser (expects original symbols)
# - Patch lexer to add symbol mapping rules
echo
echo "Restoring pristine parser (will expect original symbols)..."
cp "$YACC_FILE.pristine" "$YACC_FILE"

# Patch the lexer to add rules that map scrambled symbols back to original
echo
echo "Patching PHP lexer to recognize scrambled symbols..."
/usr/local/encrypted-execution/patch-lexer-symbols.sh "$DICT_FILE" "$LEX_FILE"

echo
echo "Scrambling complete!"
echo "Dictionary: $DICT_FILE"
